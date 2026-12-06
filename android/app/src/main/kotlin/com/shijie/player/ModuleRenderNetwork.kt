package com.shijie.player

import android.os.SystemClock
import android.webkit.WebResourceResponse
import okhttp3.Call
import okhttp3.CookieJar
import okhttp3.Dns
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.InetAddress
import java.net.Proxy
import java.net.URI
import java.net.UnknownHostException
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

internal class ModuleRenderException(
    val code: String,
    message: String,
    val status: Int? = null,
    val url: HttpUrl? = null,
) : IOException(message)

private fun isRenderChallenge(response: Response): Boolean {
    if (response.header("Cf-Mitigated")?.trim().equals("challenge", true)) return true
    val prefix = response.peekBody(64 * 1024L).string().trimStart().lowercase(Locale.ROOT)
    return (prefix.startsWith("<") || prefix.startsWith("\uFEFF<")) &&
        ("_cf_chl_opt" in prefix || "<title>just a moment" in prefix && "cloudflare" in prefix)
}

internal class ModuleRenderHosts(private val patterns: List<String>) {
    init {
        require(patterns.size in 1..128 && patterns.all { isHost(it.removePrefix("*.")) })
    }

    fun url(raw: String?): HttpUrl? {
        if (raw.isNullOrEmpty() || raw.length > 4096 || raw.any { it <= ' ' || it == '\\' }) return null
        val uri = runCatching { URI(raw) }.getOrNull() ?: return null
        val host = uri.host?.lowercase(Locale.ROOT) ?: return null
        val authority = uri.rawAuthority?.lowercase(Locale.ROOT)
        if (!uri.scheme.equals("https", true) || (authority != host && authority != "$host:443")) return null
        if (!isHost(host) || !patterns.any { it == host || it.startsWith("*.") && host.endsWith(it.drop(1)) }) {
            return null
        }
        return raw.toHttpUrlOrNull()?.takeIf { it.host == host }
    }

    fun contentPolicy(): String {
        val sources = patterns.joinToString(" ") { "https://$it:443" }
        return "default-src $sources; script-src 'unsafe-inline' $sources; style-src 'unsafe-inline' $sources; " +
            "img-src data: $sources; font-src data: $sources; connect-src $sources; " +
            "base-uri 'self'; frame-src 'none'; worker-src 'none'; object-src 'none'; " +
            "form-action 'none'; media-src 'none'; manifest-src 'none'; sandbox allow-scripts allow-same-origin"
    }

    private fun isHost(host: String): Boolean = host.length <= 253 && host.contains('.') &&
        host.split('.').all { label.matches(it) } && host.substringAfterLast('.').first() in 'a'..'z'

    private companion object {
        val label = Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")
    }
}

internal class ModuleRenderNetwork(
    private val hosts: ModuleRenderHosts,
    private val deadline: Long,
    private val userAgent: String,
) {
    data class Document(val url: HttpUrl, val response: WebResourceResponse)

    private val calls = ConcurrentHashMap.newKeySet<Call>()
    private val stopped = AtomicBoolean()
    private val resourceCount = AtomicInteger()
    private val byteCount = AtomicInteger()

    fun cancel() {
        stopped.set(true)
        calls.forEach(Call::cancel)
    }

    fun document(start: HttpUrl): Document {
        var url = start
        repeat(6) { hop ->
            val redirect = fetch(url, "GET", emptyMap()) { response ->
                if (isRenderChallenge(response)) {
                    throw ModuleRenderException("source_challenge", "站点要求完成人机验证", response.code, url)
                }
                if (response.code in redirectCodes && hop < 5) {
                    response.header("Location") ?: throw invalidRedirect()
                } else {
                    if (response.code in redirectCodes) throw invalidRedirect()
                    if (!response.isSuccessful) {
                        throw ModuleRenderException("render_http", "网页渲染收到 HTTP ${response.code}", response.code, url)
                    }
                    val type = response.body?.contentType()
                    if (type == null || "${type.type}/${type.subtype}" !in htmlTypes) {
                        throw ModuleRenderException("render_content", "渲染地址未返回 HTML 页面")
                    }
                    return Document(url, webResponse(response, hosts.contentPolicy()))
                }
            }
            if (redirect.any { it <= ' ' || it == '\\' }) throw invalidRedirect()
            val resolved = url.resolve(redirect) ?: throw invalidRedirect()
            val withFragment = if ('#' in redirect) resolved else resolved.newBuilder().fragment(url.fragment).build()
            url = hosts.url(withFragment.toString()) ?: throw invalidRedirect()
        }
        throw invalidRedirect()
    }

    fun resource(url: HttpUrl, method: String, headers: Map<String, String>): WebResourceResponse {
        if (method !in resourceMethods || resourceCount.incrementAndGet() > 64) return blockedResponse()
        return try {
            fetch(url, method, headers) { response ->
                if (response.code !in 200..599 || response.code in 300..399) return@fetch blockedResponse()
                webResponse(response)
            }
        } catch (_: IOException) {
            blockedResponse()
        } catch (_: IllegalArgumentException) {
            blockedResponse()
        }
    }

    private inline fun <T> fetch(
        url: HttpUrl,
        method: String,
        headers: Map<String, String>,
        read: (Response) -> T,
    ): T {
        val remaining = deadline - SystemClock.elapsedRealtime()
        if (remaining <= 0 || stopped.get()) throw IOException("Render stopped")
        val request = Request.Builder().url(url).method(method, null).header("User-Agent", userAgent)
        for ((name, value) in headers) {
            if (name.lowercase(Locale.ROOT) in forwardedHeaders) request.header(name, value)
        }
        val call = client.newCall(request.build())
        call.timeout().timeout(remaining, TimeUnit.MILLISECONDS)
        calls.add(call)
        try {
            if (stopped.get()) throw IOException("Render stopped")
            return call.execute().use(read)
        } finally {
            calls.remove(call)
        }
    }

    private fun webResponse(response: Response, policy: String? = null): WebResourceResponse {
        val body = response.body
        val type = body?.contentType()
        val bytes = ByteArrayOutputStream()
        if (body != null) {
            val stream = body.byteStream()
            val chunk = ByteArray(8192)
            while (true) {
                val size = stream.read(chunk)
                if (size < 0) break
                if (byteCount.addAndGet(size) > 16 * 1024 * 1024 || bytes.size() + size > 4 * 1024 * 1024) {
                    throw ModuleRenderException("render_too_large", "网页渲染资源超过大小限制")
                }
                bytes.write(chunk, 0, size)
            }
        }
        val headers = mutableMapOf("Cache-Control" to "no-store")
        for (name in response.headers.names()) {
            if (name.lowercase(Locale.ROOT) in passedResponseHeaders) {
                headers[name.lowercase(Locale.ROOT)] = response.headers.values(name).joinToString(", ")
            }
        }
        if (policy != null) {
            headers["content-security-policy"] = (response.headers.values("Content-Security-Policy") + policy).joinToString(", ")
            headers["x-dns-prefetch-control"] = "off"
        }
        return WebResourceResponse(
            type?.let { "${it.type}/${it.subtype}" },
            type?.charset()?.name(),
            response.code,
            if (response.isSuccessful) "OK" else "Request failed",
            headers,
            ByteArrayInputStream(bytes.toByteArray()),
        )
    }

    private fun invalidRedirect() = ModuleRenderException("render_redirect", "渲染页面重定向无效或超出清单范围")

    companion object {
        private val client = OkHttpClient.Builder()
            .proxy(Proxy.NO_PROXY)
            .dns(object : Dns {
                override fun lookup(hostname: String): List<InetAddress> =
                    Dns.SYSTEM.lookup(hostname).filter(::isPublicAddress).ifEmpty {
                        throw UnknownHostException("No public address for renderer")
                    }
            })
            .cookieJar(CookieJar.NO_COOKIES)
            .followRedirects(false)
            .followSslRedirects(false)
            .retryOnConnectionFailure(false)
            .build()
        private val htmlTypes = setOf("text/html", "application/xhtml+xml")
        private val redirectCodes = setOf(301, 302, 303, 307, 308)
        private val resourceMethods = setOf("GET", "HEAD", "OPTIONS")
        private val forwardedHeaders = setOf(
            "accept", "accept-language", "origin", "referer",
            "access-control-request-method", "access-control-request-headers",
        )
        private val passedResponseHeaders = setOf(
            "content-type", "access-control-allow-origin", "access-control-allow-credentials",
            "access-control-allow-methods", "access-control-allow-headers", "access-control-expose-headers",
            "cross-origin-resource-policy", "x-content-type-options", "referrer-policy",
        )

        private fun isPublicAddress(address: InetAddress): Boolean {
            val bytes = address.address.map { it.toInt() and 0xff }
            val (first, second, third, fourth) = bytes
            return when (bytes.size) {
                4 -> when (first) {
                    0, 10, 127, in 224..255 -> false
                    100 -> second !in 64..127
                    169 -> second != 254
                    172 -> second !in 16..31
                    192 -> second != 168 && (second != 0 || third !in setOf(0, 2)) && (second != 88 || third != 99)
                    198 -> second !in 18..19 && (second != 51 || third != 100)
                    203 -> second != 0 || third != 113
                    else -> true
                }
                16 -> first in 0x20..0x3f && !(first == 0x20 && second == 0x01 && third in 0..1) &&
                    !(first == 0x20 && second == 0x01 && third == 0x0d && fourth == 0xb8) &&
                    !(first == 0x20 && second == 0x02) && !(first == 0x3f && second == 0xff && third < 0x10)
                else -> false
            }
        }

        fun blockedResponse() = WebResourceResponse(
            "text/plain", "UTF-8", 403, "Blocked", mapOf("Cache-Control" to "no-store"),
            ByteArrayInputStream(ByteArray(0)),
        )
    }
}

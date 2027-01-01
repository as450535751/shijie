package com.shijie.player

import android.annotation.SuppressLint
import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.webkit.RenderProcessGoneDetail
import android.webkit.ServiceWorkerClient
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import okhttp3.HttpUrl
import org.json.JSONObject
import java.io.IOException
import java.util.ArrayDeque
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal class ModulePageRenderer(private val activity: Activity) : DefaultLifecycleObserver {
    private val handler = Handler(Looper.getMainLooper())
    private val lifecycle = (activity as? LifecycleOwner)?.lifecycle
    private val pending = ArrayDeque<RenderJob>()
    private var active: RenderJob? = null

    init {
        lifecycle?.addObserver(this)
    }

    private class RenderJob(
        val url: HttpUrl,
        val hosts: ModuleRenderHosts,
        val selector: String,
        val deadline: Long,
        val result: MethodChannel.Result,
    ) {
        lateinit var timeout: Runnable
        lateinit var checkForeground: Runnable
        var view: WebView? = null
        var network: ModuleRenderNetwork? = null
    }

    fun enqueue(call: MethodCall, result: MethodChannel.Result) {
        if (!isForeground()) {
            result.error("render_foreground", "网页渲染仅可在应用前台使用", null)
            return
        }
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
            result.error("render_unavailable", "当前 Android WebView 不支持独立渲染配置", null)
            return
        }
        if (pending.size + (if (active == null) 0 else 1) >= 4) {
            result.error("render_busy", "模块网页渲染队列已满", null)
            return
        }
        val arguments = call.arguments as? Map<*, *>
        val patterns = arguments?.get("hosts") as? List<*>
        val selector = arguments?.get("readySelector") as? String
        val url = arguments?.get("url") as? String
        val end = (arguments?.get("deadlineMs") as? Number)?.toLong() ?: 0L
        if (patterns == null || patterns.size !in 1..128 || patterns.any { it !is String } ||
            selector.isNullOrBlank() || selector.length > 512 || '\u0000' in selector
        ) {
            result.error("render_arguments", "网页渲染参数无效", null)
            return
        }
        val hosts = try {
            ModuleRenderHosts(patterns.filterIsInstance<String>())
        } catch (_: IllegalArgumentException) {
            result.error("render_arguments", "网页渲染清单域名无效", null)
            return
        }
        val address = hosts.url(url) ?: run {
            result.error("render_url", "渲染地址不在模块清单范围内", null)
            return
        }
        val remaining = (end - System.currentTimeMillis()).coerceAtMost(15_000L)
        if (remaining <= 0) {
            result.error("render_timeout", "网页渲染超时", null)
            return
        }
        val job = RenderJob(address, hosts, selector, SystemClock.elapsedRealtime() + remaining, result)
        job.timeout = Runnable { fail(job, "render_timeout", "网页渲染等待就绪超时") }
        job.checkForeground = Runnable {
            if (active === job) {
                if (isForeground()) handler.postDelayed(job.checkForeground, 125L)
                else cancelAll()
            }
        }
        pending.addLast(job)
        handler.postDelayed(job.timeout, remaining)
        pump()
    }

    private fun isForeground() = lifecycle?.currentState == Lifecycle.State.RESUMED &&
        !activity.isFinishing && !activity.isDestroyed && activity.hasWindowFocus()

    override fun onPause(owner: LifecycleOwner) = cancelAll()

    override fun onDestroy(owner: LifecycleOwner) {
        cancelAll()
        owner.lifecycle.removeObserver(this)
    }

    private fun cancelAll() {
        while (pending.isNotEmpty()) fail(pending.last(), "render_foreground", "应用离开前台，网页渲染已取消")
        active?.let { fail(it, "render_foreground", "应用离开前台，网页渲染已取消") }
    }

    private fun pump() {
        if (active != null || !isForeground()) return
        val job = pending.pollFirst() ?: return
        active = job
        if (SystemClock.elapsedRealtime() >= job.deadline) {
            fail(job, "render_timeout", "网页渲染等待就绪超时")
            return
        }
        handler.postDelayed(job.checkForeground, 125L)
        try {
            val view = createView(job)
            val network = ModuleRenderNetwork(job.hosts, job.deadline, view.settings.userAgentString)
            job.network = network
            worker.execute {
                try {
                    val page = network.document(job.url)
                    handler.post {
                        if (active !== job) return@post
                        if (!isForeground()) {
                            fail(job, "render_foreground", "应用离开前台，网页渲染已取消")
                            return@post
                        }
                        try {
                            load(job, view, network, page)
                        } catch (_: RuntimeException) {
                            fail(job, "render_load", "网页渲染加载失败")
                        }
                    }
                } catch (error: ModuleRenderException) {
                    handler.post {
                        val details = error.status?.let { mapOf("status" to it, "url" to error.url.toString()) }
                        fail(job, error.code, error.message.orEmpty(), details)
                    }
                } catch (_: IOException) {
                    handler.post { fail(job, "render_load", "网页渲染请求失败") }
                } catch (_: RuntimeException) {
                    handler.post { fail(job, "render_load", "网页渲染加载失败") }
                }
            }
        } catch (_: RuntimeException) {
            fail(job, "render_unavailable", "Android WebView 独立渲染配置初始化失败")
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun createView(job: RenderJob): WebView {
        val view = WebView(activity).also { job.view = it }
        WebViewCompat.setProfile(view, "shijie-module-render-v1")
        val profile = WebViewCompat.getProfile(view)
        check(profile.name == "shijie-module-render-v1")
        profile.cookieManager.setAcceptCookie(false)
        profile.cookieManager.setAcceptThirdPartyCookies(view, false)
        val serviceWorkers = profile.serviceWorkerController
        serviceWorkers.serviceWorkerWebSettings.apply {
            blockNetworkLoads = true
            allowContentAccess = false
            allowFileAccess = false
        }
        serviceWorkers.setServiceWorkerClient(object : ServiceWorkerClient() {
            override fun shouldInterceptRequest(request: WebResourceRequest): WebResourceResponse =
                ModuleRenderNetwork.blockedResponse()
        })
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = false
            allowContentAccess = false
            allowFileAccess = false
            blockNetworkLoads = true
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            cacheMode = WebSettings.LOAD_NO_CACHE
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
            setGeolocationEnabled(false)
        }
        view.webChromeClient = WebChromeClient()
        val decor = activity.window.decorView
        val width = View.MeasureSpec.makeMeasureSpec(decor.width.coerceAtLeast(1), View.MeasureSpec.EXACTLY)
        val height = View.MeasureSpec.makeMeasureSpec(decor.height.coerceAtLeast(1), View.MeasureSpec.EXACTLY)
        view.measure(width, height)
        view.layout(0, 0, view.measuredWidth, view.measuredHeight)
        return view
    }

    private fun load(job: RenderJob, view: WebView, network: ModuleRenderNetwork, page: ModuleRenderNetwork.Document) {
        val sessionDocument = page.url.withoutFragment()
        val served = AtomicBoolean()
        var polling = false
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if (request.isForMainFrame) failNavigation(job)
                return true
            }

            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
                val requestURL = job.hosts.url(request.url.toString()) ?: return ModuleRenderNetwork.blockedResponse()
                if (request.isForMainFrame) {
                    if (request.method == "GET" && requestURL.withoutFragment() == sessionDocument && served.compareAndSet(false, true)) {
                        return page.response
                    }
                    failNavigation(job)
                    return ModuleRenderNetwork.blockedResponse()
                }
                return network.resource(requestURL, request.method, request.requestHeaders)
            }

            override fun onPageStarted(view: WebView, url: String?, favicon: android.graphics.Bitmap?) {
                if (job.hosts.url(url)?.withoutFragment() != sessionDocument) failNavigation(job)
            }

            override fun onPageFinished(view: WebView, url: String?) {
                if (active !== job || polling) return
                if (!served.get() || job.hosts.url(url) == null || job.hosts.url(view.url) == null) {
                    failNavigation(job)
                    return
                }
                polling = true
                poll(job, view)
            }

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (request.isForMainFrame) handler.post { fail(job, "render_load", "网页渲染加载失败") }
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                fail(job, "render_process", "网页渲染进程已退出")
                return true
            }
        }
        view.loadUrl(page.url.toString())
    }

    private fun poll(job: RenderJob, view: WebView) {
        if (active !== job) return
        if (!isForeground()) {
            fail(job, "render_foreground", "应用离开前台，网页渲染已取消")
            return
        }
        val selector = JSONObject.quote(job.selector)
        val script = """
            (() => {
              try {
                if (!document.querySelector($selector) || document.readyState === 'loading') return {wait: true};
                const html = document.documentElement.outerHTML;
                if (html.length > 262144) return {large: true};
                return {url: location.href, html};
              } catch (_) {
                return {invalid: true};
              }
            })()
        """.trimIndent()
        view.evaluateJavascript(script) { raw ->
            if (active !== job) return@evaluateJavascript
            val output = runCatching { JSONObject(raw) }.getOrNull()
            when {
                output == null || output.optBoolean("wait") -> handler.postDelayed({ poll(job, view) }, 125L)
                output.optBoolean("invalid") -> fail(job, "render_selector", "网页渲染就绪选择器无效")
                output.optBoolean("large") -> fail(job, "render_too_large", "渲染后的 HTML 超过大小限制")
                else -> {
                    val url = job.hosts.url(output.optString("url"))
                    if (url == null || url != job.hosts.url(view.url)) {
                        failNavigation(job)
                    } else if (!isForeground()) {
                        fail(job, "render_foreground", "应用离开前台，网页渲染已取消")
                    } else if (SystemClock.elapsedRealtime() >= job.deadline) {
                        fail(job, "render_timeout", "网页渲染等待就绪超时")
                    } else if (retire(job)) {
                        job.result.success(mapOf("ok" to true, "html" to output.optString("html"), "url" to url.toString()))
                        pump()
                    }
                }
            }
        }
    }

    private fun HttpUrl.withoutFragment() = newBuilder().fragment(null).build()

    private fun failNavigation(job: RenderJob) {
        handler.post { fail(job, "render_navigation", "网页渲染期间发生未允许的文档导航") }
    }

    private fun fail(job: RenderJob, code: String, message: String, details: Map<String, Any>? = null) {
        if (!retire(job)) return
        job.result.error(code, message, details)
        pump()
    }

    private fun retire(job: RenderJob): Boolean {
        if (active === job) active = null else if (!pending.remove(job)) return false
        handler.removeCallbacks(job.timeout)
        handler.removeCallbacks(job.checkForeground)
        job.network?.cancel()
        job.view?.let { view ->
            runCatching { view.stopLoading() }
            runCatching { view.destroy() }
        }
        return true
    }

    private companion object {
        val worker = Executors.newSingleThreadExecutor()
    }
}

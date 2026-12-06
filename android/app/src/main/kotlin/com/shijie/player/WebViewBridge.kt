package com.shijie.player

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Dialog
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.TypedValue
import android.view.Gravity
import android.view.ViewGroup
import android.view.WindowInsets
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.LinearLayout
import android.widget.TextView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import android.net.Uri

class WebViewBridge(
    private val activity: Activity,
    messenger: BinaryMessenger
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "duanju/webview")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val moduleRenderer by lazy { ModulePageRenderer(activity) }
    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "openChallenge" -> {
                val url = call.argument<String>("url")?.trim().orEmpty()
                if (!isHttpsPage(Uri.parse(url))) {
                    result.error("invalid_args", "缺少验证地址", null)
                    return
                }
                mainHandler.post { showChallengeDialog(url, result) }
            }
            "renderPage" -> mainHandler.post { moduleRenderer.enqueue(call, result) }
            else -> result.notImplemented()
        }
    }

    private fun isHttpsPage(url: Uri): Boolean =
        url.scheme.equals("https", ignoreCase = true) && !url.host.isNullOrBlank() && url.userInfo == null

    @SuppressLint("SetJavaScriptEnabled")
    private fun showChallengeDialog(url: String, result: MethodChannel.Result) {
        if (activity.isFinishing || activity.isDestroyed) {
            result.success(mapOf("ok" to false))
            return
        }
        var settled = false
        val dialog = Dialog(activity, android.R.style.Theme_DeviceDefault_NoActionBar)
        val root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#0A0A0C"))
        }

        val dp = activity.resources.displayMetrics.density
        val resId = activity.resources.getIdentifier("status_bar_height", "dimen", "android")
        val fallbackTopInset = if (resId > 0) activity.resources.getDimensionPixelSize(resId) else (28 * dp).toInt()
        val hPad = (14 * dp).toInt()
        val vPad = (10 * dp).toInt()
        val toolbar = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.parseColor("#141418"))
            setPadding(hPad, fallbackTopInset + vPad, hPad, vPad)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            root.setOnApplyWindowInsetsListener { _, insets ->
                val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
                val top = maxOf(bars.top, fallbackTopInset)
                toolbar.setPadding(hPad + bars.left, top + vPad, hPad + bars.right, vPad)
                insets
            }
        }

        val cancelBtn = TextView(activity).apply {
            text = "取消"
            setTextColor(Color.parseColor("#B0B0BC"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            gravity = Gravity.CENTER
            minHeight = (44 * dp).toInt()
            minWidth = (56 * dp).toInt()
            setPadding((12 * dp).toInt(), (8 * dp).toInt(), (12 * dp).toInt(), (8 * dp).toInt())
        }
        val titleView = TextView(activity).apply {
            text = "完成验证后点击「完成」"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        val doneBtn = TextView(activity).apply {
            text = "完成"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            gravity = Gravity.CENTER
            minHeight = (40 * dp).toInt()
            minWidth = (68 * dp).toInt()
            setPadding((16 * dp).toInt(), (8 * dp).toInt(), (16 * dp).toInt(), (8 * dp).toInt())
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#FF2E54"))
                cornerRadius = 999f
            }
        }

        toolbar.addView(cancelBtn)
        toolbar.addView(titleView)
        toolbar.addView(doneBtn)

        val webView = WebView(activity).apply {
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f
            )
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.useWideViewPort = true
            settings.loadWithOverviewMode = true
            settings.allowFileAccess = false
            settings.allowContentAccess = false
        }
        val cookieManager = CookieManager.getInstance()
        cookieManager.setAcceptThirdPartyCookies(webView, false)

        fun finishChallenge(ok: Boolean) {
            if (settled) return
            settled = true
            cookieManager.flush()
            runCatching {
                root.removeView(webView)
                webView.stopLoading()
                webView.destroy()
            }
            runCatching { dialog.dismiss() }
            result.success(mapOf("ok" to ok))
        }

        webView.webChromeClient = WebChromeClient()
        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean =
                request.isForMainFrame && !isHttpsPage(request.url)
        }

        cancelBtn.setOnClickListener { finishChallenge(false) }
        doneBtn.setOnClickListener { finishChallenge(true) }
        dialog.setOnCancelListener { finishChallenge(false) }

        root.addView(toolbar)
        root.addView(webView)
        dialog.setContentView(root)
        dialog.show()
        webView.loadUrl(url)
    }

}

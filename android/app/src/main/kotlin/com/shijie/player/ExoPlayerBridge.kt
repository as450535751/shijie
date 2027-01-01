package com.shijie.player

import android.app.ActivityManager
import android.content.Context
import android.graphics.ImageFormat
import android.graphics.Rect
import android.hardware.HardwareBuffer
import android.media.ImageReader
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.SparseArray
import android.view.Surface
import androidx.annotation.OptIn
import androidx.annotation.RequiresApi
import androidx.media3.common.C
import androidx.media3.common.ColorInfo
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.TransferListener
import androidx.media3.exoplayer.DecoderCounters
import androidx.media3.exoplayer.DecoderReuseEvaluation
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.effect.LanczosResample
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.roundToInt

@OptIn(UnstableApi::class)
class ExoPlayerBridge(
    context: Context,
    messenger: BinaryMessenger,
    private val textures: TextureRegistry,
    private val strings: AppStrings,
) {
    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, "duanju/exoplayer")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val instances = SparseArray<ExoPlayerInstance>()
    private var nextId = 1
    private var needsSoftwareCrop: Boolean? = null

    private fun shouldUseImageReaderSurface(software: Boolean): Boolean {
        if (!software || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        needsSoftwareCrop?.let { return it }
        val probe = textures.createSurfaceProducer()
        return try {
            probe.getSurface()
            (!probe.handlesCropAndRotation()).also { needsSoftwareCrop = it }
        } finally {
            probe.release()
        }
    }

    init {
        channel.setMethodCallHandler(::onMethodCall)
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "shaderDirectory" -> {
                try {
                    result.success(VideoShaders.directory(appContext).absolutePath)
                } catch (_: Exception) {
                    result.error("shader_unavailable", strings[R.string.shader_unavailable], null)
                }
            }
            "enhancement" -> withInstance(call, result) { instance ->
                result.success(
                    instance.setEnhancement(
                        call.argument<String>("tag"),
                        call.argument<String>("mode").orEmpty(),
                        call.argument<Int>("width") ?: 0,
                        call.argument<Int>("height") ?: 0,
                    ),
                )
            }
            "create" -> {
                val id = nextId++
                val software = call.argument<Boolean>("software") == true
                val lowMemory = call.argument<Boolean>("lowMemory") == true || isLowMemoryDevice()
                val cacheSeconds = call.argument<Int>("cacheSeconds")?.coerceIn(60, 1_800)
                val instance = ExoPlayerInstance(
                    id = id,
                    context = appContext,
                    textures = textures,
                    handler = mainHandler,
                    software = software,
                    lowMemory = lowMemory,
                    cacheSeconds = cacheSeconds,
                    useImageReader = shouldUseImageReaderSurface(software),
                    emit = ::emitEvent,
                )
                instances.put(id, instance)
                result.success(mapOf("id" to id, "textureId" to instance.textureId))
            }
            "open" -> withInstance(call, result) { instance ->
                val url = call.argument<String>("url").orEmpty()
                if (url.isEmpty()) {
                    result.error("invalid_url", strings[R.string.missing_playback_url], null)
                    return@withInstance
                }
                val headers = readHeaders(call.argument<Map<*, *>>("headers"))
                val startMs = (call.argument<Number>("startMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                val play = call.argument<Boolean>("play") != false
                val tag = call.argument<String>("tag")
                instance.open(url, headers, startMs, play, tag)
                result.success(null)
            }
            "setNext" -> withInstance(call, result) { instance ->
                val url = call.argument<String>("url").orEmpty()
                if (url.isEmpty()) {
                    instance.clearNext()
                } else {
                    val headers = readHeaders(call.argument<Map<*, *>>("headers"))
                    val tag = call.argument<String>("tag")
                    instance.setNext(url, headers, tag)
                }
                result.success(null)
            }
            "clearNext" -> withInstance(call, result) { instance ->
                instance.clearNext()
                result.success(null)
            }
            "advanceNext" -> withInstance(call, result) { instance ->
                val play = call.argument<Boolean>("play") != false
                result.success(instance.advanceNext(play))
            }
            "play" -> withInstance(call, result) { instance ->
                instance.play()
                result.success(null)
            }
            "pause" -> withInstance(call, result) { instance ->
                instance.pause()
                result.success(null)
            }
            "stop" -> withInstance(call, result) { instance ->
                instance.stop()
                result.success(null)
            }
            "seek" -> withInstance(call, result) { instance ->
                val positionMs = (call.argument<Number>("positionMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                instance.seek(positionMs)
                result.success(null)
            }
            "setRate" -> withInstance(call, result) { instance ->
                val rate = (call.argument<Number>("rate")?.toFloat() ?: 1f).coerceIn(0.25f, 8f)
                instance.setRate(rate)
                result.success(null)
            }
            "setVolume" -> withInstance(call, result) { instance ->
                val volume = (call.argument<Number>("volume")?.toFloat() ?: 100f).coerceIn(0f, 100f)
                instance.setVolume(volume)
                result.success(null)
            }
            "screenshot" -> withInstance(call, result) { instance ->
                instance.screenshot(
                    call.argument<String>("tag"),
                    call.argument<String>("format") == "image/png",
                    call.argument<Boolean>("preview") == true,
                    result,
                )
            }
            "networkSpeed" -> withInstance(call, result) { instance ->
                result.success(instance.networkSpeed())
            }
            "diagnostics" -> withInstance(call, result) { instance ->
                result.success(instance.diagnostics())
            }
            "dispose" -> {
                val id = call.argument<Int>("id")
                if (id != null) {
                    instances.get(id)?.dispose()
                    instances.remove(id)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun withInstance(
        call: MethodCall,
        result: MethodChannel.Result,
        action: (ExoPlayerInstance) -> Unit,
    ) {
        val id = call.argument<Int>("id")
        val instance = if (id != null) instances.get(id) else null
        if (instance == null) {
            result.error("missing_player", strings[R.string.missing_player], null)
            return
        }
        action(instance)
    }

    private fun emitEvent(id: Int, event: Map<String, Any?>) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            channel.invokeMethod("event", event + ("id" to id))
        } else {
            mainHandler.post { channel.invokeMethod("event", event + ("id" to id)) }
        }
    }

    private fun isLowMemoryDevice(): Boolean {
        val activity = appContext.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        return activity?.isLowRamDevice ?: false
    }

    private fun readHeaders(raw: Map<*, *>?): Map<String, String> {
        if (raw == null || raw.isEmpty()) return emptyMap()
        val headers = LinkedHashMap<String, String>(raw.size)
        for ((key, value) in raw) {
            if (key != null && value != null) {
                headers[key.toString()] = value.toString()
            }
        }
        return headers
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        for (i in 0 until instances.size()) {
            instances.valueAt(i).dispose()
        }
        instances.clear()
    }
}

@OptIn(UnstableApi::class)
private class ExoPlayerInstance(
    private val id: Int,
    private val context: Context,
    textures: TextureRegistry,
    private val handler: Handler,
    private val software: Boolean,
    private val lowMemory: Boolean,
    private val cacheSeconds: Int?,
    useImageReader: Boolean,
    private val emit: (Int, Map<String, Any?>) -> Unit,
) : Player.Listener {

    private val maxBufferMs = cacheSeconds?.times(1_000) ?: if (lowMemory) 20_000 else 35_000

    private val surfaceHost: VideoSurfaceHost =
        if (useImageReader && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ImageReaderSurfaceHost(
                textures = textures,
                handler = handler,
                onCropChanged = ::emitVideoCrop,
            )
        } else {
            ProducerSurfaceHost(
                textures = textures,
                onAvailable = ::handleSurfaceAvailable,
                onCleanup = ::handleSurfaceCleanup,
            )
        }
    val textureId: Long = surfaceHost.textureId

    private val bytesTransferred = AtomicLong(0L)
    private var lastBytes = 0L
    private var lastSpeedAt = SystemClock.elapsedRealtime()
    private var lastSpeedBps = 0L

    private val transferListener = object : TransferListener {
        override fun onTransferInitializing(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean) {}
        override fun onTransferStart(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean) {}
        override fun onBytesTransferred(
            source: DataSource,
            dataSpec: DataSpec,
            isNetwork: Boolean,
            bytesTransferred: Int,
        ) {
            if (isNetwork && bytesTransferred > 0) {
                this@ExoPlayerInstance.bytesTransferred.addAndGet(bytesTransferred.toLong())
            }
        }
        override fun onTransferEnd(source: DataSource, dataSpec: DataSpec, isNetwork: Boolean) {}
    }

    private var player: ExoPlayer
    private var currentSource: MediaSource? = null
    private var queuedSource: MediaSource? = null
    private var effectsPipeline = false
    private var effectsFailed = false
    private var enhancement = "off"
    private var outputSize = Size.UNKNOWN
    private var sourceSize = Size.UNKNOWN
    private var sourceHdr = false
    private var enhancementAllowed = false
    private var softwareCodec = software
    private val videoListener = object : AnalyticsListener {
        override fun onVideoDecoderInitialized(
            eventTime: AnalyticsListener.EventTime,
            decoderName: String,
            initializedTimestampMs: Long,
            initializationDurationMs: Long,
        ) {
            if (disposed) return
            val name = decoderName.lowercase()
            val fallback = software || name.startsWith("omx.google.") || name.startsWith("c2.android.") ||
                name.startsWith("c2.google.") || name.startsWith("omx.ffmpeg.") || ".sw." in name
            if (softwareCodec == fallback) return
            softwareCodec = fallback
            if (effectsPipeline) {
                player.videoFormat?.let { updateInputSize(it) }
            } else {
                emitVideoSize(player.videoSize)
            }
        }

        override fun onVideoInputFormatChanged(
            eventTime: AnalyticsListener.EventTime,
            format: Format,
            decoderReuseEvaluation: DecoderReuseEvaluation?,
        ) {
            if (!disposed && effectsPipeline) updateInputSize(format)
        }

        private fun updateInputSize(format: Format) {
            if (format.width <= 0 || format.height <= 0) return
            val rotated = format.rotationDegrees == 90 || format.rotationDegrees == 270
            val size = if (rotated) {
                VideoSize(format.height, format.width, 1f / format.pixelWidthHeightRatio)
            } else {
                VideoSize(format.width, format.height, format.pixelWidthHeightRatio)
            }
            emitVideoSize(size, format)
        }
    }
    private var needsSurface = true
    private var disposed = false
    private var lastPositionMs = -1L
    private var lastBufferedMs = -1L
    private var lastDurationMs = -1L
    private var lastVideoWidth = 0
    private var lastVideoHeight = 0
    private var lastVideoRotation = 0
    private var currentTag: String? = null
    private var hasPlayableVideoTrack = false
    private var unsupportedVideoReported = false
    private var videoFrameObserved = false
    private var screenshotPending = false
    private var renderedCountersRef: DecoderCounters? = null
    private var renderedFramesBaseline = 0
    private var imageFramesBaseline: Long? = null
    private var watchedSinceMs = 0L
    private var watchedPositionMs = 0L
    private var videoStallReported = false

    private val progressPoller = object : Runnable {
        override fun run() {
            if (disposed) return
            emitProgress(force = false)
            if (player.playbackState == Player.STATE_READY || player.playbackState == Player.STATE_BUFFERING) {
                handler.postDelayed(this, 250L)
            }
        }
    }

    init {
        player = buildPlayer()
    }

    private fun buildPlayer(): ExoPlayer {
        val renderersFactory = DefaultRenderersFactory(context)
            .setEnableDecoderFallback(true)
            .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_OFF)
        if (software) {
            renderersFactory.setMediaCodecSelector(SoftwarePreferredCodecSelector)
        }
        val minBufferMs = if (cacheSeconds != null) {
            (maxBufferMs - if (lowMemory) 8_000 else 15_000).coerceAtLeast(
                if (lowMemory) 1_000 else 1_500,
            )
        } else {
            if (lowMemory) 8_000 else 15_000
        }
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                minBufferMs,
                maxBufferMs,
                if (lowMemory) 1_000 else 1_500,
                if (lowMemory) 2_500 else 4_000,
            )
            .setTargetBufferBytes(if (lowMemory) 12 * 1024 * 1024 else 32 * 1024 * 1024)
            .setPrioritizeTimeOverSizeThresholds(true)
            .build()

        val instance = ExoPlayer.Builder(context, renderersFactory)
            .setLoadControl(loadControl)
            .build()

        val surface = surfaceHost.surface
        instance.setVideoSurface(surface)
        needsSurface = surface == null
        instance.addListener(this)
        instance.addAnalyticsListener(videoListener)
        return instance
    }

    private fun signalOutputSize() {
        if (needsSurface || !effectsPipeline || outputSize.width <= 0 || outputSize.height <= 0) return
        for (i in 0 until player.rendererCount) {
            if (player.getRendererType(i) == C.TRACK_TYPE_VIDEO) {
                player.createMessage(player.getRenderer(i))
                    .setType(Renderer.MSG_SET_VIDEO_OUTPUT_RESOLUTION)
                    .setPayload(outputSize)
                    .send()
            }
        }
    }

    private fun resizeOutput(size: Size) {
        if (size.width <= 0 || size.height <= 0) return
        if (size != outputSize || !effectsPipeline) {
            outputSize = size
            surfaceHost.setSize(size.width, size.height)
            if (effectsPipeline && !needsSurface) player.setVideoSurface(surfaceHost.surface)
        }
        signalOutputSize()
    }

    private fun reportEnhancement(mode: String) {
        enhancement = mode
        emit(id, mapOf("type" to "enhancement", "mode" to mode, "tag" to currentTag))
    }

    fun setEnhancement(tag: String?, mode: String, width: Int, height: Int): String {
        if (disposed || tag != currentTag) return "off"
        val allowed = enhancementAllowed && !effectsFailed && !needsSurface &&
            player.mediaItemCount > 0 && player.playbackState != Player.STATE_ENDED &&
            width > lastVideoWidth && height > lastVideoHeight &&
            width <= 2 * lastVideoWidth && height <= 2 * lastVideoHeight &&
            max(width, height) <= 1920 && minOf(width, height) <= 1080
        val requested = when {
            !allowed -> "off"
            mode == "anime" && max(lastVideoWidth, lastVideoHeight) <= 1280 &&
                minOf(lastVideoWidth, lastVideoHeight) <= 720 -> "anime"
            mode == "light" || mode == "anime" -> "light"
            else -> "off"
        }
        val target = if (requested == "off") sourceSize else Size(width, height)
        if (requested == enhancement && outputSize == target) return enhancement
        if (!effectsPipeline && requested == "off") return "off"
        try {
            val refreshPausedFrame = width > 0 && height > 0 && !player.playWhenReady &&
                player.playbackState == Player.STATE_READY && player.isCurrentMediaItemSeekable &&
                !player.isCurrentMediaItemLive
            val prepareEffects = !effectsPipeline || refreshPausedFrame
            val effects = when (requested) {
                "anime" -> listOf(AnimeUpscale(width, height) {
                    handler.post {
                        if (!disposed && currentTag == tag && enhancement == "anime" &&
                            outputSize == target
                        ) reportEnhancement("light")
                    }
                })
                "light" -> listOf(LanczosResample.scaleToFit(width, height))
                else -> emptyList()
            }
            if (prepareEffects) {
                player.stop()
                effectsPipeline = true
            }
            watchedSinceMs = 0L
            player.setVideoEffects(effects)
            resizeOutput(target)
            enhancement = requested
            if (prepareEffects) player.prepare()
        } catch (_: Exception) {
            recoverDirectOutput()
        }
        return enhancement
    }

    private fun recoverDirectOutput(): Boolean {
        val source = currentSource ?: return false
        if (!effectsPipeline || effectsFailed) return false
        effectsFailed = true
        effectsPipeline = false
        enhancementAllowed = false
        val old = player
        val position = old.currentPosition.coerceAtLeast(0)
        val play = old.playWhenReady
        val volume = old.volume
        val speed = old.playbackParameters
        old.removeListener(this)
        old.removeAnalyticsListener(videoListener)
        old.release()
        reportEnhancement("off")
        watchedSinceMs = 0L
        resizeOutput(sourceSize)
        player = buildPlayer()
        player.volume = volume
        player.playbackParameters = speed
        player.setMediaSource(source, position)
        queuedSource?.let { player.addMediaSource(it) }
        player.playWhenReady = play
        player.prepare()
        return true
    }

    fun open(url: String, headers: Map<String, String>, startMs: Long, play: Boolean, tag: String?) {
        if (disposed) return
        setEnhancement(currentTag, "off", 0, 0)
        enhancementAllowed = false
        queuedSource = null
        resetVideoTrackState()
        surfaceHost.resetCrop()
        lastPositionMs = -1L
        lastBufferedMs = -1L
        lastDurationMs = -1L
        lastVideoWidth = 0
        lastVideoHeight = 0
        lastVideoRotation = 0
        currentTag = tag
        val source = buildMediaSource(url, headers, tag)
        currentSource = source
        player.setMediaSource(source, startMs)
        player.playWhenReady = play
        player.prepare()
        emit(
            id,
            mapOf(
                "type" to "state",
                "playing" to play,
                "completed" to false,
                "buffering" to true,
                "positionMs" to startMs,
                "bufferedMs" to startMs,
                "durationMs" to 0L,
            ),
        )
        scheduleProgress()
    }

    fun setNext(url: String, headers: Map<String, String>, tag: String?) {
        if (disposed || player.mediaItemCount == 0) return
        val currentIndex = player.currentMediaItemIndex
        val nextIndex = currentIndex + 1
        while (player.mediaItemCount > nextIndex) {
            player.removeMediaItem(player.mediaItemCount - 1)
        }
        val source = buildMediaSource(url, headers, tag)
        queuedSource = source
        player.addMediaSource(source)
    }

    fun clearNext() {
        queuedSource = null
        if (disposed || player.mediaItemCount <= 1) return
        val currentIndex = player.currentMediaItemIndex
        val nextIndex = currentIndex + 1
        while (player.mediaItemCount > nextIndex) {
            player.removeMediaItem(player.mediaItemCount - 1)
        }
    }

    fun advanceNext(play: Boolean): Boolean {
        if (disposed || !player.hasNextMediaItem()) return false
        player.seekToNextMediaItem()
        player.playWhenReady = play
        if (player.playbackState == Player.STATE_IDLE) {
            player.prepare()
        }
        scheduleProgress()
        return true
    }

    fun play() {
        if (disposed) return
        if (player.playbackState == Player.STATE_ENDED) {
            player.seekTo(0L)
        }
        player.playWhenReady = true
        player.play()
        scheduleProgress()
    }

    fun pause() {
        if (disposed) return
        player.pause()
        emitProgress(force = true)
    }

    fun stop() {
        if (disposed) return
        setEnhancement(currentTag, "off", 0, 0)
        currentSource = null
        queuedSource = null
        enhancementAllowed = false
        handler.removeCallbacks(progressPoller)
        resetVideoTrackState()
        player.stop()
        player.clearMediaItems()
        currentTag = null
        lastPositionMs = -1L
        lastBufferedMs = -1L
        lastDurationMs = -1L
        emit(
            id,
            mapOf(
                "type" to "state",
                "playing" to false,
                "completed" to false,
                "buffering" to false,
                "positionMs" to 0L,
                "bufferedMs" to 0L,
                "durationMs" to 0L,
            ),
        )
    }

    fun seek(positionMs: Long) {
        if (disposed) return
        watchedSinceMs = 0L
        player.seekTo(positionMs)
        emitProgress(force = true)
    }

    fun setRate(rate: Float) {
        if (disposed) return
        player.playbackParameters = PlaybackParameters(rate)
        emit(id, mapOf("type" to "rate", "rate" to rate.toDouble()))
    }

    fun setVolume(volume: Float) {
        if (disposed) return
        player.volume = (volume / 100f).coerceIn(0f, 1f)
        emit(id, mapOf("type" to "volume", "volume" to volume.toDouble()))
    }

    fun networkSpeed(): Long {
        val now = SystemClock.elapsedRealtime()
        val total = bytesTransferred.get()
        val elapsed = now - lastSpeedAt
        if (elapsed >= 250L) {
            val delta = (total - lastBytes).coerceAtLeast(0L)
            lastSpeedBps = delta * 1000L / elapsed
            lastBytes = total
            lastSpeedAt = now
        }
        return lastSpeedBps
    }

    fun diagnostics(): Map<String, Any?> {
        val video = player.videoFormat
        val audio = player.audioFormat
        val decoder = player.videoDecoderCounters
        return mapOf(
            "backend" to "exoplayer",
            "software" to software,
            "lowMemory" to lowMemory,
            "maxBufferMs" to maxBufferMs,
            "videoCodec" to (video?.sampleMimeType ?: "none"),
            "audioCodec" to (audio?.sampleMimeType ?: "none"),
            "fps" to (video?.frameRate?.takeIf { it > 0f }?.toDouble() ?: 0.0),
            "width" to lastVideoWidth,
            "height" to lastVideoHeight,
            "enhancement" to enhancement,
            "outputWidth" to outputSize.width,
            "outputHeight" to outputSize.height,
            "droppedFrames" to (decoder?.droppedBufferCount ?: 0),
            "renderedFrames" to (decoder?.renderedOutputBufferCount ?: 0),
        )
    }

    fun screenshot(tag: String?, png: Boolean, preview: Boolean, result: MethodChannel.Result) {
        if (disposed || needsSurface || screenshotPending || !videoFrameObserved ||
            tag.isNullOrEmpty() || tag != currentTag || player.videoFormat?.drmInitData != null ||
            lastVideoWidth <= 0 || lastVideoHeight <= 0
        ) return result.success(null)
        val surface = surfaceHost.surface
        if (surface == null || !surface.isValid) return result.success(null)
        val maxEdge = when {
            preview -> 480
            lowMemory -> 1280
            else -> 1920
        }
        screenshotPending = true
        VideoFrameCapture.copy(surface, lastVideoWidth, lastVideoHeight, lastVideoRotation, maxEdge, png) { bytes ->
            handler.post {
                screenshotPending = false
                result.success(if (!disposed && currentTag == tag && videoFrameObserved) bytes else null)
            }
        }
    }

    private fun buildMediaSource(url: String, headers: Map<String, String>, tag: String?): MediaSource {
        val requestHeaders = LinkedHashMap<String, String>()
        var userAgent: String? = null
        for ((key, value) in headers) {
            if (value.isEmpty()) continue
            if (key.equals("User-Agent", ignoreCase = true)) {
                userAgent = value
            } else {
                requestHeaders[key] = value
            }
        }
        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(20_000)
            .setTransferListener(transferListener)
            .setUserAgent(userAgent)
            .setDefaultRequestProperties(requestHeaders)
        val dataSourceFactory = DefaultDataSource.Factory(context, httpFactory)
            .setTransferListener(transferListener)

        val uri = if (url.startsWith("/")) Uri.fromFile(File(url)) else Uri.parse(url)
        val builder = MediaItem.Builder().setUri(uri)
        if (!tag.isNullOrEmpty()) {
            builder.setMediaId(tag)
        }
        return DefaultMediaSourceFactory(dataSourceFactory).createMediaSource(builder.build())
    }

    private fun scheduleProgress() {
        handler.removeCallbacks(progressPoller)
        handler.post(progressPoller)
    }

    private fun resetVideoTrackState() {
        watchedSinceMs = 0L
        hasPlayableVideoTrack = false
        unsupportedVideoReported = false
        videoFrameObserved = false
        videoStallReported = false
    }

    private fun watchVideoFrames(positionMs: Long) {
        if (!hasPlayableVideoTrack || needsSurface || !player.isPlaying ||
            player.playbackState != Player.STATE_READY || videoStallReported
        ) {
            watchedSinceMs = 0L
            return
        }
        val now = SystemClock.elapsedRealtime()
        val counters = player.videoDecoderCounters
        counters?.ensureUpdated()
        val renderedFrames = counters?.renderedOutputBufferCount ?: 0
        val imageFrames = surfaceHost.pushedFrames
        val hasNewFrame = if (imageFrames != null) {
            imageFrames != imageFramesBaseline
        } else {
            renderedFrames > if (counters === renderedCountersRef) renderedFramesBaseline else 0
        }
        if (watchedSinceMs == 0L || hasNewFrame || positionMs < watchedPositionMs) {
            if (watchedSinceMs != 0L && hasNewFrame) videoFrameObserved = true
            watchedSinceMs = now
            watchedPositionMs = positionMs
            renderedCountersRef = counters
            renderedFramesBaseline = renderedFrames
            imageFramesBaseline = imageFrames
            return
        }
        val fps = player.videoFormat?.frameRate ?: 0f
        val timeoutMs = if (fps in 0.01f..<0.75f) (3_000 / fps).toLong() else 4_000L
        if (now - watchedSinceMs < timeoutMs || positionMs - watchedPositionMs < 750L) return
        videoStallReported = true
        val cause = if (videoFrameObserved) "VIDEO_FRAME_STALLED" else "NO_VIDEO_FRAME_RENDERED"
        val detail = "$cause (rendered=$renderedFrames, forwarded=$imageFrames, positionMs=$positionMs)"
        emit(id, mapOf("type" to "error", "message" to detail))
    }

    private fun isVideoTrackGroup(group: Tracks.Group): Boolean {
        if (group.type != C.TRACK_TYPE_VIDEO) return false
        for (i in 0 until group.length) {
            val mime = group.getTrackFormat(i).sampleMimeType
            if (mime == null || !mime.startsWith("image/")) return true
        }
        return false
    }

    private fun emitProgress(force: Boolean) {
        if (disposed) return
        val positionMs = player.currentPosition.coerceAtLeast(0L)
        val rawDuration = player.duration
        val durationMs = if (rawDuration != C.TIME_UNSET && rawDuration >= 0L) rawDuration else 0L
        val bufferedAheadMs = (player.bufferedPosition - positionMs).coerceAtLeast(0L)
        val queuedMs = player.totalBufferedDuration.coerceAtLeast(0L)
        val bufferedEndMs = positionMs + minOf(bufferedAheadMs, queuedMs)
        val bufferedMs = if (durationMs > 0L) minOf(bufferedEndMs, durationMs) else bufferedEndMs
        val frameWasObserved = videoFrameObserved
        watchVideoFrames(positionMs)
        if (!force && frameWasObserved == videoFrameObserved &&
            positionMs == lastPositionMs &&
            bufferedMs == lastBufferedMs &&
            durationMs == lastDurationMs
        ) {
            return
        }
        lastPositionMs = positionMs
        lastBufferedMs = bufferedMs
        lastDurationMs = durationMs
        emit(
            id,
            mapOf(
                "type" to "progress",
                "positionMs" to positionMs,
                "bufferedMs" to bufferedMs,
                "durationMs" to durationMs,
                "firstFrameTag" to if (videoFrameObserved) currentTag else null,
            ),
        )
    }

    private fun emitVideoCrop(left: Double, top: Double, right: Double, bottom: Double) {
        if (disposed) return
        emit(
            id,
            mapOf(
                "type" to "videoCrop",
                "left" to left,
                "top" to top,
                "right" to right,
                "bottom" to bottom,
            ),
        )
    }

    private fun emitVideoSize(size: VideoSize, format: Format? = player.videoFormat) {
        if (disposed) return
        val rawWidth = size.width
        val rawHeight = size.height
        if (rawWidth <= 0 || rawHeight <= 0) return
        var width = rawWidth
        val height = rawHeight
        val par = size.pixelWidthHeightRatio
        if (par > 0f && par != 1f) {
            width = max(1, (width * par).roundToInt())
        }
        val rotation = if (!surfaceHost.handlesCropAndRotation && !effectsPipeline) {
            val raw = format?.rotationDegrees ?: 0
            if (raw == 0 || raw == 90 || raw == 180 || raw == 270) raw else 0
        } else {
            0
        }
        val hdr = ColorInfo.isTransferHdr(format?.colorInfo)
        val allowed = !softwareCodec && !effectsFailed && !hdr && format != null &&
            format.drmInitData == null && format.rotationDegrees == 0 &&
            format.sampleMimeType != "video/dolby-vision"
        val newSize = Size(rawWidth, rawHeight)
        if (width == lastVideoWidth && height == lastVideoHeight && rotation == lastVideoRotation &&
            sourceHdr == hdr && enhancementAllowed == allowed && sourceSize == newSize
        ) return
        sourceHdr = hdr
        sourceSize = newSize
        enhancementAllowed = allowed
        if (enhancement != "off") {
            setEnhancement(currentTag, "off", 0, 0)
            reportEnhancement("off")
        } else {
            resizeOutput(sourceSize)
        }
        lastVideoWidth = width
        lastVideoHeight = height
        lastVideoRotation = rotation
        emit(
            id,
            mapOf(
                "type" to "videoSize",
                "width" to width,
                "height" to height,
                "rotation" to rotation,
                "hdr" to hdr,
                "canEnhance" to allowed,
            ),
        )
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        if (disposed) return
        val buffering = playbackState == Player.STATE_BUFFERING
        val completed = playbackState == Player.STATE_ENDED
        emitProgress(force = true)
        emit(
            id,
            mapOf(
                "type" to "playbackState",
                "buffering" to buffering,
                "completed" to completed,
                "playing" to player.isPlaying,
            ),
        )
        if (playbackState == Player.STATE_READY || playbackState == Player.STATE_BUFFERING) {
            scheduleProgress()
        } else {
            handler.removeCallbacks(progressPoller)
        }
    }

    override fun onIsPlayingChanged(isPlaying: Boolean) {
        if (disposed) return
        watchedSinceMs = 0L
        emit(id, mapOf("type" to "playing", "playing" to isPlaying))
        if (isPlaying) scheduleProgress()
    }

    override fun onRenderedFirstFrame() {
        if (disposed) return
        videoFrameObserved = true
        watchedSinceMs = 0L
        val tag = player.currentMediaItem?.mediaId ?: return
        if (tag.isNotEmpty()) {
            emit(id, mapOf("type" to "firstFrame", "tag" to tag))
        }
    }

    override fun onVideoSizeChanged(videoSize: VideoSize) {
        if (!effectsPipeline) emitVideoSize(videoSize)
    }

    override fun onTracksChanged(tracks: Tracks) {
        if (disposed) return
        var hasAnyVideo = false
        var hasPlayableVideo = false
        var hasAudio = false
        val unsupportedVideoCodecs = LinkedHashSet<String>()
        for (group in tracks.groups) {
            when (group.type) {
                C.TRACK_TYPE_VIDEO -> {
                    if (!isVideoTrackGroup(group)) continue
                    hasAnyVideo = true
                    if (group.isSelected || group.isSupported(true)) {
                        hasPlayableVideo = true
                    } else {
                        for (i in 0 until group.length) {
                            group.getTrackFormat(i).sampleMimeType
                                ?.takeIf { it.isNotEmpty() }
                                ?.let { unsupportedVideoCodecs.add(it) }
                        }
                    }
                }
                C.TRACK_TYPE_AUDIO -> {
                    if (group.isSelected || group.isSupported(true)) {
                        hasAudio = true
                    }
                }
            }
        }
        hasPlayableVideoTrack = hasPlayableVideo
        if (hasAnyVideo && !hasPlayableVideo) {
            watchedSinceMs = 0L
            if (!unsupportedVideoReported) {
                unsupportedVideoReported = true
                val detail = if (unsupportedVideoCodecs.isEmpty()) {
                    "UNSUPPORTED_VIDEO_TRACK"
                } else {
                    "UNSUPPORTED_VIDEO_TRACK: ${unsupportedVideoCodecs.joinToString(",")}"
                }
                emit(id, mapOf("type" to "error", "message" to detail))
            }
            return
        }
        emit(
            id,
            mapOf(
                "type" to "tracks",
                "hasVideo" to hasPlayableVideo,
                "hasAudio" to hasAudio,
            ),
        )
        if (!effectsPipeline) emitVideoSize(player.videoSize)
    }

    override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
        if (disposed || mediaItem == null) return
        val nextTag = mediaItem.mediaId
        if (nextTag.isNotEmpty() && nextTag != currentTag &&
            (reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO ||
                reason == Player.MEDIA_ITEM_TRANSITION_REASON_SEEK)
        ) {
            currentSource = queuedSource ?: currentSource
            queuedSource = null
            setEnhancement(currentTag, "off", 0, 0)
            currentTag = nextTag
            resetVideoTrackState()
            surfaceHost.resetCrop()
            val currentIndex = player.currentMediaItemIndex
            if (currentIndex > 0) {
                player.removeMediaItems(0, currentIndex)
            }
            lastPositionMs = -1L
            lastBufferedMs = -1L
            lastDurationMs = -1L
            emit(
                id,
                mapOf(
                    "type" to "transition",
                    "tag" to nextTag,
                    "auto" to (reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO),
                ),
            )
            emitProgress(force = true)
        }
    }

    override fun onPlayerError(error: PlaybackException) {
        if (disposed) return
        if ((error.errorCode == PlaybackException.ERROR_CODE_VIDEO_FRAME_PROCESSOR_INIT_FAILED ||
                error.errorCode == PlaybackException.ERROR_CODE_VIDEO_FRAME_PROCESSING_FAILED) &&
            recoverDirectOutput()
        ) return
        if (error.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW) {
            player.seekToDefaultPosition()
            player.prepare()
            return
        }
        val detail = buildString {
            append(error.errorCodeName)
            error.message?.takeIf { it.isNotEmpty() }?.let {
                append(": ")
                append(it)
            }
            error.cause?.message?.takeIf { it.isNotEmpty() }?.let {
                append(" (")
                append(it)
                append(')')
            }
        }
        emit(id, mapOf("type" to "error", "message" to detail))
    }

    private fun handleSurfaceAvailable() {
        if (!disposed && needsSurface) {
            val surface = surfaceHost.surface
            player.setVideoSurface(surface)
            needsSurface = surface == null
            signalOutputSize()
            watchedSinceMs = 0L
        }
    }

    private fun handleSurfaceCleanup() {
        if (!disposed) {
            watchedSinceMs = 0L
            player.setVideoSurface(null)
            needsSurface = true
        }
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        handler.removeCallbacks(progressPoller)
        player.removeListener(this)
        player.removeAnalyticsListener(videoListener)
        player.setVideoSurface(null)
        player.release()
        surfaceHost.release()
    }
}

private interface VideoSurfaceHost {
    val textureId: Long
    val surface: Surface?
    val handlesCropAndRotation: Boolean
    val pushedFrames: Long? get() = null
    fun setSize(width: Int, height: Int)
    fun resetCrop()
    fun release()
}

private class ProducerSurfaceHost(
    textures: TextureRegistry,
    private val onAvailable: () -> Unit,
    private val onCleanup: () -> Unit,
) : VideoSurfaceHost, TextureRegistry.SurfaceProducer.Callback {
    private val producer: TextureRegistry.SurfaceProducer = textures.createSurfaceProducer()

    init {
        producer.setCallback(this)
    }

    override val textureId: Long = producer.id()
    override val surface: Surface?
        get() = producer.surface
    override val handlesCropAndRotation: Boolean = producer.handlesCropAndRotation()

    override fun setSize(width: Int, height: Int) {
        producer.setSize(width, height)
    }

    override fun resetCrop() {}

    override fun onSurfaceAvailable() = onAvailable()

    override fun onSurfaceCleanup() = onCleanup()

    override fun release() {
        producer.setCallback(null)
        producer.release()
    }
}

@RequiresApi(Build.VERSION_CODES.Q)
private class ImageReaderSurfaceHost(
    textures: TextureRegistry,
    handler: Handler,
    private val onCropChanged: (Double, Double, Double, Double) -> Unit,
) : VideoSurfaceHost {
    private val entry: TextureRegistry.ImageTextureEntry = textures.createImageTexture()
    private val reader: ImageReader = createImageReader()
    private var released = false
    override var pushedFrames: Long = 0L
        private set
    private var cropDirty = true
    private var expectedWidth = 0
    private var expectedHeight = 0
    private var lastImageWidth = 0
    private var lastImageHeight = 0
    private var lastCropRect: Rect? = null
    private var lastLeft = 0.0
    private var lastTop = 0.0
    private var lastRight = 1.0
    private var lastBottom = 1.0

    init {
        reader.setOnImageAvailableListener({ currentReader ->
            val image = try {
                currentReader.acquireLatestImage()
            } catch (_: IllegalStateException) {
                null
            } ?: return@setOnImageAvailableListener
            if (released) {
                image.close()
                return@setOnImageAvailableListener
            }
            val crop = image.cropRect
            if (cropDirty ||
                image.width != lastImageWidth ||
                image.height != lastImageHeight ||
                crop != lastCropRect
            ) {
                cropDirty = false
                lastImageWidth = image.width
                lastImageHeight = image.height
                lastCropRect = Rect(crop)
                val buffer = image.hardwareBuffer
                val bufferWidth = buffer?.width ?: image.width
                val bufferHeight = buffer?.height ?: image.height
                buffer?.close()
                updateCrop(bufferWidth, bufferHeight, crop)
            }
            entry.pushImage(image)
            pushedFrames++
        }, handler)
    }

    override val textureId: Long = entry.id()
    override val surface: Surface
        get() = reader.surface
    override val handlesCropAndRotation: Boolean = false

    override fun setSize(width: Int, height: Int) {
        if (expectedWidth == width && expectedHeight == height) return
        expectedWidth = width
        expectedHeight = height
        cropDirty = true
    }

    override fun resetCrop() {
        expectedWidth = 0
        expectedHeight = 0
        lastImageWidth = 0
        lastImageHeight = 0
        lastCropRect = null
        cropDirty = true
    }

    private fun updateCrop(bufferWidth: Int, bufferHeight: Int, crop: Rect) {
        if (bufferWidth <= 0 || bufferHeight <= 0) return
        var leftPx = crop.left.coerceIn(0, bufferWidth - 1)
        var topPx = crop.top.coerceIn(0, bufferHeight - 1)
        var rightPx = crop.right.coerceIn(leftPx + 1, bufferWidth)
        var bottomPx = crop.bottom.coerceIn(topPx + 1, bufferHeight)
        if (leftPx == 0 && rightPx == bufferWidth && expectedWidth in 1 until bufferWidth) {
            rightPx = expectedWidth
        }
        if (topPx == 0 && bottomPx == bufferHeight && expectedHeight in 1 until bufferHeight) {
            bottomPx = expectedHeight
        }
        val left = if (leftPx > 0) ((leftPx + 1.0) / bufferWidth).coerceIn(0.0, 0.99) else 0.0
        val top = if (topPx > 0) ((topPx + 1.0) / bufferHeight).coerceIn(0.0, 0.99) else 0.0
        val right = if (rightPx < bufferWidth) ((rightPx - 1.0) / bufferWidth).coerceIn(left + 0.01, 1.0) else 1.0
        val bottom = if (bottomPx < bufferHeight) ((bottomPx - 1.0) / bufferHeight).coerceIn(top + 0.01, 1.0) else 1.0
        if (left == lastLeft && top == lastTop && right == lastRight && bottom == lastBottom) {
            return
        }
        lastLeft = left
        lastTop = top
        lastRight = right
        lastBottom = bottom
        onCropChanged(left, top, right, bottom)
    }

    override fun release() {
        if (released) return
        released = true
        reader.setOnImageAvailableListener(null, null)
        entry.release()
        reader.close()
    }

    private fun createImageReader(): ImageReader {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ImageReader.Builder(1, 1)
                .setMaxImages(MAX_READER_IMAGES)
                .setImageFormat(ImageFormat.PRIVATE)
                .setUsage(HardwareBuffer.USAGE_GPU_SAMPLED_IMAGE)
                .build()
        } else {
            ImageReader.newInstance(
                1,
                1,
                ImageFormat.PRIVATE,
                MAX_READER_IMAGES,
                HardwareBuffer.USAGE_GPU_SAMPLED_IMAGE,
            )
        }
    }

    private companion object {
        const val MAX_READER_IMAGES = 8
    }
}

@OptIn(UnstableApi::class)
private object SoftwarePreferredCodecSelector : MediaCodecSelector {
    override fun getDecoderInfos(
        mimeType: String,
        requiresSecureDecoder: Boolean,
        requiresTunnelingDecoder: Boolean,
    ): MutableList<MediaCodecInfo> {
        val all = MediaCodecSelector.DEFAULT.getDecoderInfos(
            mimeType,
            requiresSecureDecoder,
            requiresTunnelingDecoder,
        )
        val software = all.filter { info ->
            val name = info.name.lowercase()
            name.startsWith("c2.android.") || name.startsWith("omx.google.") || info.softwareOnly
        }
        return if (software.isNotEmpty()) software.toMutableList() else all.toMutableList()
    }
}

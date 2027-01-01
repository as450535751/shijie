package com.shijie.player

import android.content.Context
import android.opengl.GLES20
import androidx.annotation.OptIn
import androidx.media3.common.VideoFrameProcessingException
import androidx.media3.common.util.GlProgram
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BaseGlShaderProgram
import androidx.media3.effect.GlEffect
import androidx.media3.effect.GlShaderProgram
import androidx.media3.effect.LanczosResample
import java.io.File

internal object VideoShaders {
    const val ANIME = "Anime4K_Upscale_CNN_x2_S.glsl"
    private val models = listOf(ANIME, "FSRCNNX_x2_8-0-4-1.glsl", "FSRCNNX_x2_16-0-4-1_enhance.glsl")
    private var prepared = false

    @Synchronized
    fun directory(context: Context): File {
        val directory = File(context.cacheDir, "video_shaders")
        if (prepared && models.all { File(directory, it).isFile }) return directory
        directory.mkdirs()
        for (model in models) {
            val temp = File(directory, "$model.tmp")
            context.assets.open("video_shaders/$model").use { input ->
                temp.outputStream().use { output -> input.copyTo(output) }
            }
            check(temp.renameTo(File(directory, model)))
        }
        prepared = true
        return directory
    }
}

@OptIn(UnstableApi::class)
internal class AnimeUpscale(
    private val width: Int,
    private val height: Int,
    private val onFallback: () -> Unit,
) : GlEffect {
    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram {
        try {
            check(!useHdr && GlUtil.getContextMajorVersion() >= 3)
            val extensions = GLES20.glGetString(GLES20.GL_EXTENSIONS).orEmpty()
            check("GL_EXT_color_buffer_half_float" in extensions || "GL_EXT_color_buffer_float" in extensions)
            val model = context.assets.open("video_shaders/${VideoShaders.ANIME}")
                .bufferedReader().use { it.readText() }
            return AnimeProgram(width, height, model)
        } catch (_: Exception) {
            onFallback()
            return LanczosResample.scaleToFit(width, height).toGlShaderProgram(context, useHdr)
        }
    }
}

@OptIn(UnstableApi::class)
private class AnimeProgram(
    private val width: Int,
    private val height: Int,
    model: String,
) : BaseGlShaderProgram(false, 1) {
    private val programs = mutableListOf<GlProgram>()
    private val textures = IntArray(2)
    private val buffers = IntArray(2)
    private val output = IntArray(1)
    private var sourceWidth = 0
    private var sourceHeight = 0

    init {
        try {
            for (source in AnimeShaderCode.fragments(model)) {
                val program = GlProgram(AnimeShaderCode.vertex, source)
                programs.add(program)
                program.setBufferAttribute("aPosition", GlUtil.getNormalizedCoordinateBounds(), 4)
            }
        } catch (error: Exception) {
            programs.forEach { it.delete() }
            throw error
        }
    }

    override fun configure(inputWidth: Int, inputHeight: Int): Size {
        try {
            releaseBuffers()
            sourceWidth = inputWidth
            sourceHeight = inputHeight
            val step = floatArrayOf(1f / inputWidth, 1f / inputHeight)
            for (i in textures.indices) {
                textures[i] = GlUtil.createTexture(inputWidth, inputHeight, true)
                buffers[i] = GlUtil.createFboForTexture(textures[i])
            }
            for (program in programs) program.setFloatsUniform("uStep", step)
            return Size(width, height)
        } catch (error: Exception) {
            throw VideoFrameProcessingException.from(error)
        }
    }

    override fun drawFrame(inputTexId: Int, presentationTimeUs: Long) {
        GLES20.glGetIntegerv(GLES20.GL_FRAMEBUFFER_BINDING, output, 0)
        try {
            var input = inputTexId
            for ((index, program) in programs.withIndex()) {
                val slot = index % 2
                if (index == programs.lastIndex) {
                    GlUtil.focusFramebufferUsingCurrentContext(output[0], width, height)
                    program.setSamplerTexIdUniform("uBase", inputTexId, 1)
                } else {
                    GlUtil.focusFramebufferUsingCurrentContext(buffers[slot], sourceWidth, sourceHeight)
                }
                program.use()
                program.setSamplerTexIdUniform("uInput", input, 0)
                program.bindAttributesAndUniforms()
                GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
                GlUtil.checkGlError()
                input = textures[slot]
            }
        } catch (error: Exception) {
            throw VideoFrameProcessingException.from(error, presentationTimeUs)
        }
    }

    private fun releaseBuffers() {
        for (i in buffers.indices) {
            if (buffers[i] != 0) GlUtil.deleteFbo(buffers[i])
            if (textures[i] != 0) GlUtil.deleteTexture(textures[i])
            buffers[i] = 0
            textures[i] = 0
        }
    }

    override fun release() {
        try {
            releaseBuffers()
            programs.forEach { it.delete() }
        } catch (error: Exception) {
            throw VideoFrameProcessingException.from(error)
        } finally {
            super.release()
        }
    }
}

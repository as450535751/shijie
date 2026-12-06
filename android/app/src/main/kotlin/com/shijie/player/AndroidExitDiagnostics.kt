package com.shijie.player

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.os.Process
import android.util.AtomicFile
import androidx.annotation.RequiresApi
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

internal object AndroidExitDiagnostics {
    private const val preferencesName = "exit_diagnostics"
    private const val maxStackChars = 12_000
    private lateinit var preferences: SharedPreferences
    private lateinit var crashFile: AtomicFile
    private var previousSession: String? = null
    private val recordingCrash = AtomicBoolean()

    @Synchronized
    fun install(context: Context) {
        if (::preferences.isInitialized) return
        preferences = context.getSharedPreferences(preferencesName, Context.MODE_PRIVATE)
        crashFile = AtomicFile(File(context.noBackupFilesDir, "last-java-crash.txt"))
        val phase = preferences.getString("phase", null)
        val phaseTime = preferences.getLong("phaseTime", 0)
        val pid = preferences.getInt("pid", 0)
        if (phase != null && phaseTime > 0 && pid > 0) {
            previousSession = "[Android 会话线索] ${time(phaseTime)} PID=$pid，" +
                "上次活动阶段：$phase。退出原因未知，此记录不代表崩溃。"
        }
        val previousHandler = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                if (recordingCrash.compareAndSet(false, true)) runCatching { saveCrash(thread, error) }
            } finally {
                if (previousHandler != null) {
                    previousHandler.uncaughtException(thread, error)
                } else {
                    Process.killProcess(Process.myPid())
                }
            }
        }
        phase("启动中")
    }

    fun phase(value: String) {
        if (!::preferences.isInitialized) return
        runCatching {
            preferences.edit().putString("phase", value)
                .putLong("phaseTime", System.currentTimeMillis())
                .putInt("pid", Process.myPid())
                .apply()
        }
    }

    fun collect(context: Context): Map<String, Any> {
        val entries = mutableListOf<String>()
        var lastExit = 0L
        var lastCrash = 0L
        val exitInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            runCatching { systemExits(context) }.getOrNull()
        } else null
        if (exitInfo == null) {
            previousSession?.let(entries::add)
        } else {
            val cursor = preferences.getLong("lastSystemExit", 0)
            for ((timestamp, entry) in exitInfo) {
                if (timestamp <= cursor) continue
                entries.add(entry)
                lastExit = maxOf(lastExit, timestamp)
            }
        }
        runCatching {
            val crash = crashFile.openRead().bufferedReader().use { reader ->
                val timestamp = reader.readLine()?.toLongOrNull() ?: return@use null
                timestamp to reader.readText().trimEnd()
            }
            if (crash != null && crash.first > preferences.getLong("lastJavaCrash", 0)) {
                lastCrash = crash.first
                entries.add(crash.second)
            }
        }
        return mapOf("entries" to entries, "lastExit" to lastExit, "lastCrash" to lastCrash)
    }

    @Synchronized
    fun acknowledge(lastExit: Long, lastCrash: Long) {
        val edit = preferences.edit()
        if (lastExit > preferences.getLong("lastSystemExit", 0)) edit.putLong("lastSystemExit", lastExit)
        if (lastCrash > preferences.getLong("lastJavaCrash", 0)) edit.putLong("lastJavaCrash", lastCrash)
        edit.apply()
        previousSession = null
    }

    private fun saveCrash(thread: Thread, error: Throwable) {
        val timestamp = System.currentTimeMillis()
        val text = "[Android Java/Kotlin 未捕获异常] ${time(timestamp)} " +
            "PID=${Process.myPid()}，线程=${thread.name.take(120)}\n" +
            error.stackTraceToString().take(maxStackChars)
        val output = crashFile.startWrite()
        try {
            output.write("$timestamp\n$text".toByteArray(Charsets.UTF_8))
            crashFile.finishWrite(output)
        } catch (failure: Throwable) {
            crashFile.failWrite(output)
            throw failure
        }
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private fun systemExits(context: Context): List<Pair<Long, String>> {
        val manager = checkNotNull(context.getSystemService(ActivityManager::class.java))
        return manager.getHistoricalProcessExitReasons(context.packageName, 0, 16)
            .filter { it.processName == context.packageName }
            .sortedBy { it.timestamp }
            .map { info ->
                val reason = when (info.reason) {
                    ApplicationExitInfo.REASON_EXIT_SELF -> "进程主动退出"
                    ApplicationExitInfo.REASON_SIGNALED -> "进程收到信号"
                    ApplicationExitInfo.REASON_LOW_MEMORY -> "系统记录为低内存"
                    ApplicationExitInfo.REASON_CRASH -> "Java/Kotlin 崩溃"
                    ApplicationExitInfo.REASON_CRASH_NATIVE -> "原生崩溃"
                    ApplicationExitInfo.REASON_ANR -> "应用无响应"
                    ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "初始化失败"
                    ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "资源占用过高"
                    ApplicationExitInfo.REASON_USER_REQUESTED -> "系统记录为用户请求"
                    ApplicationExitInfo.REASON_USER_STOPPED -> "系统记录为用户停止"
                    ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "依赖进程终止"
                    ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "权限变更"
                    else -> "其他或未知"
                }
                val entry = "[Android 系统进程退出] ${time(info.timestamp)} PID=${info.pid}，" +
                    "$reason（reason=${info.reason}，status=${info.status}，" +
                    "importance=${info.importance}，pss=${info.pss} KB，rss=${info.rss} KB）"
                info.timestamp to entry
            }
    }

    private fun time(timestamp: Long): String =
        SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.ROOT).format(Date(timestamp))
}

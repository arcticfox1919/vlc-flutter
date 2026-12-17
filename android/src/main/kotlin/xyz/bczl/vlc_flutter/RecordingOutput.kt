package xyz.bczl.vlc_flutter

import android.os.FileObserver
import android.system.Os
import android.system.OsConstants
import java.io.Closeable
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeout

// VLC 4 eap29 can defer opening its muxer until record(false) and omit both
// RecordChanged callbacks. Watch a private directory so concurrent players
// and pre-existing files can never be confused with this recording.
internal class RecordingOutput(private val folder: File) : Closeable {
    val staging = File(folder, "vlc-capture-${UUID.randomUUID()}")
    private val finished = CompletableDeferred<File>()

    @Suppress("DEPRECATION") // The File overload requires API 29.
    private val observer = object : FileObserver(staging.path, CLOSE_WRITE) {
        override fun onEvent(event: Int, path: String?) {
            if (event and CLOSE_WRITE != 0 && path != null && path.startsWith("vlc-record-") && '/' !in path) {
                finished.complete(File(staging, path))
            }
        }
    }

    fun start() {
        check(staging.mkdir()) { "Cannot create recording directory" }
        observer.startWatching()
    }

    suspend fun publish(): String {
        val file = withTimeout(10000) { finished.await() }
        val info = Os.lstat(file.path)
        check(OsConstants.S_ISREG(info.st_mode) && info.st_size > 0) { "Invalid or empty recording" }
        val output = File.createTempFile("vlc-record-", ".${file.extension}", folder)
        if (!file.renameTo(output)) {
            output.delete()
            error("Cannot finalize recording")
        }
        return output.absolutePath
    }

    override fun close() {
        observer.stopWatching()
        // Never remove an unfinished recording or another file recursively.
        staging.delete()
    }
}

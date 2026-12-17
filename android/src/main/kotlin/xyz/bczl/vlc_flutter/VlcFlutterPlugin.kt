package xyz.bczl.vlc_flutter

import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import org.videolan.libvlc.interfaces.IMedia
import android.net.Uri
import android.os.SystemClock
import android.view.Surface
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.view.TextureRegistry
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.videolan.libvlc.LibVLC
import org.videolan.libvlc.Media
import org.videolan.libvlc.MediaPlayer

private const val RECORD_RESERVE = 8L * 1024 * 1024

/** Engine-scoped API. Only the surfaces and event delivery run on the main thread. */
class VlcFlutterPlugin : FlutterPlugin, VLCPlayerApi {
    private lateinit var binding: FlutterPlugin.FlutterPluginBinding
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val registry = Mutex()
    private val players = mutableMapOf<Long, Player>()
    private var attached = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        this.binding = binding
        attached = true
        VLCPlayerApiRegistrar().register(this, binding)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attached = false
        VLCPlayerApiRegistrar().unregister(this, binding)
        scope.launch {
            release()
            scope.cancel()
        }
    }

    private suspend fun <T> command(id: Long, block: suspend () -> T): T =
        withContext(Dispatchers.Main.immediate) {
            val owner = player(id)
            owner.commands.withLock {
                check(!owner.closed && attached)
                block()
            }
        }

    private suspend fun <T> lifecycle(block: suspend () -> T): T = registry.withLock {
        withContext(Dispatchers.Main.immediate) { block() }
    }

    private fun player(id: Long): Player = players[id]
        ?: throw FlutterError("unknown-player", "Player $id has been released")

    private suspend fun <T> use(id: Long, block: (MediaPlayer) -> T): T = command(id) {
        val p = player(id)
        withContext(Dispatchers.IO) { block(p.mediaPlayer) }
    }

    override suspend fun create(options: List<String>): Long = lifecycle {
        check(attached) { "Flutter engine has detached" }
        val producer = binding.textureRegistry.createSurfaceProducer()
        producer.setSize(1, 1)
        var vlc: LibVLC? = null
        var mp: MediaPlayer? = null
        var managed: Player? = null
        try {
            // Materialize the Surface before native initialization so Flutter's
            // SurfaceTexture fallback can also release a failed creation safely.
            check(producer.surface.isValid) { "Flutter texture Surface is invalid" }
            withContext(Dispatchers.IO) {
                val instance = LibVLC(binding.applicationContext, ArrayList(options))
                vlc = instance
                mp = TextureMediaPlayer(instance)
            }
            check(attached) { "Flutter engine has detached" }
            val p = Player(producer, vlc!!, mp!!)
            managed = p
            producer.setCallback(p)
            p.attach()
            players[producer.id()] = p
            producer.id()
        } catch (error: Throwable) {
            withContext(NonCancellable) {
                if (managed != null) managed.close()
                else {
                    withContext(Dispatchers.IO) { mp?.release(); vlc?.release() }
                    producer.release()
                }
            }
            throw error
        }
    }

    override suspend fun dispose(vid: Long) = lifecycle {
        players[vid]?.let { p -> p.commands.withLock { players.remove(vid); p.close() } }
        Unit
    }

    override suspend fun release() = lifecycle {
        val all = players.values.toList()
        for (p in all) p.commands.withLock {
            players.remove(p.producer.id())
            p.close()
        }
    }

    override suspend fun setDefaultBufferSize(width: Long, height: Long, textureId: Long) = command(textureId) {
        require(width in 1..16384 && height in 1..16384 && width * height <= 16777216) { "Invalid texture dimensions" }
        val p = player(textureId)
        if (p.width != width.toInt() || p.height != height.toInt()) {
            p.width = width.toInt()
            p.height = height.toInt()
            p.producer.setSize(p.width, p.height)
            p.mediaPlayer.vlcVout.setWindowSize(p.width, p.height)
            p.attach() // ImageReader-backed producers replace their Surface on resize.
            p.sizeChanged()
            if (p.scaleType == 2L) p.applyScale()
        }
    }

    private fun source(p: Player, uri: String, path: String, options: JSONArray = JSONArray()) {
        require(uri.isNotEmpty() || path.isNotEmpty()) { "A media URI or path is required" }
        val media = if (uri.isNotEmpty()) Media(p.libVlc, Uri.parse(uri)) else Media(p.libVlc, path)
        try {
            // The VLC 4 AImage interop aborts on VP9 WebM frames without a
            // MediaCodec picture context. Use VLC's software decoder for WebM.
            if (media.uri.path?.endsWith(".webm", ignoreCase = true) == true) {
                media.setHWDecoderEnabled(false, false)
            }
            for (i in 0 until options.length()) media.addOption(options.getString(i))
            p.mediaPlayer.media = media
        } finally {
            // MediaPlayer retains its own reference.
            media.release()
        }
    }

    override suspend fun setDataSource(uri: String, path: String, textureId: Long) = command(textureId) {
        val p = player(textureId)
        p.cancelRecovery()
        withContext(Dispatchers.IO) { source(p, uri, path) }
    }
    override suspend fun play(uri: String, path: String, textureId: Long) = command(textureId) {
        val p = player(textureId)
        p.cancelRecovery()
        withContext(Dispatchers.IO) {
            if (uri.isNotEmpty() || path.isNotEmpty()) source(p, uri, path)
            p.mediaPlayer.play()
        }
    }
    override suspend fun stop(textureId: Long) = command(textureId) {
        val p = player(textureId)
        p.cancelRecovery()
        withContext(Dispatchers.IO) { p.mediaPlayer.stop() }
    }
    override suspend fun pause(textureId: Long) = command(textureId) {
        val p = player(textureId)
        p.cancelRecovery()
        withContext(Dispatchers.IO) { p.mediaPlayer.pause() }
    }
    override suspend fun setVideoScale(value: Long, textureId: Long) = command(textureId) {
        require(value in 0..5)
        val p = player(textureId)
        p.scaleType = value
        p.applyScale()
    }
    override suspend fun getVideoScale(textureId: Long): Long = command(textureId) { player(textureId).scaleType }
    override suspend fun getScale(textureId: Long): Double = use(textureId) { it.scale.toDouble() }
    override suspend fun setScale(scale: Double, textureId: Long) = use(textureId) { it.scale = scale.toFloat() }
    override suspend fun getAspectRatio(textureId: Long): String = use(textureId) { it.aspectRatio ?: "" }
    override suspend fun setAspectRatio(aspect: String, textureId: Long) = use(textureId) { it.aspectRatio = aspect.ifEmpty { null } }
    override suspend fun setRate(rate: Double, textureId: Long) = use(textureId) { it.rate = rate.toFloat() }
    override suspend fun getRate(textureId: Long): Double = use(textureId) { it.rate.toDouble() }
    override suspend fun isPlaying(textureId: Long): Boolean = use(textureId) { it.isPlaying }
    override suspend fun isSeekable(textureId: Long): Boolean = use(textureId) { it.isSeekable }
    override suspend fun getPlayerState(textureId: Long): Long = use(textureId) { it.playerState.toLong() }
    override suspend fun getVolume(textureId: Long): Long = use(textureId) { it.volume.toLong() }
    override suspend fun setVolume(volume: Long, textureId: Long): Long = use(textureId) { it.setVolume(volume.toInt()).toLong() }
    override suspend fun getTime(textureId: Long): Long = use(textureId) { it.time }
    override suspend fun setTime(time: Long, textureId: Long): Long = use(textureId) { it.setTime(time) }
    override suspend fun getPosition(textureId: Long): Double = use(textureId) { it.position.toDouble() }
    override suspend fun setPosition(pos: Double, textureId: Long) = use(textureId) { it.position = pos.toFloat() }
    override suspend fun getLength(textureId: Long): Long = use(textureId) { it.length }
    override suspend fun addSlave(type: Long, uri: String, path: String, select: Boolean, textureId: Long): Boolean = use(textureId) {
        require(type in 0..1 && (uri.isNotEmpty() || path.isNotEmpty()))
        if (uri.isNotEmpty()) it.addSlave(type.toInt(), Uri.parse(uri), select)
        else it.addSlave(type.toInt(), path, select)
    }
    override suspend fun setVideoTitleDisplay(position: Long, timeout: Long, textureId: Long) = use(textureId) {
        it.setVideoTitleDisplay(position.toInt(), timeout.toInt())
    }
    override suspend fun tracks(kind: Long, textureId: Long) = use(textureId) { mp ->
        require(kind in 0..2)
        val rows = JSONArray()
        for (t in mp.getTracks(kind.toInt()).orEmpty()) {
            val row = JSONObject().put("id", t.id).put("name", t.name)
                .put("language", t.language).put("selected", t.selected).put("bitrate", t.bitrate)
            if (t is IMedia.VideoTrack) row.put("width", t.width).put("height", t.height)
                .put("fpsNum", t.frameRateNum).put("fpsDen", t.frameRateDen)
            if (t is IMedia.AudioTrack) row.put("channels", t.channels).put("sampleRate", t.rate)
            rows.put(row)
        }
        rows.toString()
    }
    override suspend fun selectTrack(trackId: String, textureId: Long) = use(textureId) { it.selectTrack(trackId) }
    override suspend fun selectTracks(kind: Long, ids: String, textureId: Long) = use(textureId) {
        require(kind in 0..2)
        it.selectTracks(kind.toInt(), ids)
    }
    override suspend fun unselectTracks(kind: Long, textureId: Long) = use(textureId) {
        require(kind in 0..2)
        it.unselectTrackType(kind.toInt())
    }
    override suspend fun getAudioDelay(textureId: Long) = use(textureId) { it.audioDelay }
    override suspend fun setAudioDelay(delay: Long, textureId: Long) = use(textureId) { it.setAudioDelay(delay) }
    override suspend fun getSubtitleDelay(textureId: Long) = use(textureId) { it.spuDelay }
    override suspend fun setSubtitleDelay(delay: Long, textureId: Long) = use(textureId) { it.setSpuDelay(delay) }
    override suspend fun getChapter(textureId: Long) = use(textureId) { it.chapter.toLong() }
    override suspend fun setChapter(chapter: Long, textureId: Long) = use(textureId) { it.chapter = chapter.toInt() }
    override suspend fun nextChapter(textureId: Long) = use(textureId) { it.nextChapter(); Unit }
    override suspend fun previousChapter(textureId: Long) = use(textureId) { it.previousChapter(); Unit }
    override suspend fun getTitle(textureId: Long) = use(textureId) { it.title.toLong() }
    override suspend fun setTitle(title: Long, textureId: Long) = use(textureId) { it.title = title.toInt() }
    override suspend fun navigate(action: Long, textureId: Long) = use(textureId) { it.navigate(action.toInt()) }
    override suspend fun getTeletext(textureId: Long) = use(textureId) { it.teletext.toLong() }
    override suspend fun setTeletext(page: Long, textureId: Long) = use(textureId) { it.teletext = page.toInt() }
    override suspend fun getTeletextTransparency(textureId: Long) = use(textureId) { it.teletextTransparency }
    override suspend fun setTeletextTransparency(enabled: Boolean, textureId: Long) = use(textureId) { it.teletextTransparency = enabled }
    override suspend fun metadata(field: Long, textureId: Long) = use(textureId) {
        require(field in 0..24)
        val media = it.media ?: return@use ""
        try { media.getMeta(field.toInt(), true).orEmpty() } finally { media.release() }
    }
    override suspend fun statistics(textureId: Long) = use(textureId) {
        val media = it.media ?: return@use ""
        try {
            val s = media.stats ?: return@use ""
            JSONObject().put("readBytes", s.readBytes).put("inputBitrate", s.inputBitrate.toDouble())
                .put("demuxReadBytes", s.demuxReadBytes).put("demuxBitrate", s.demuxBitrate.toDouble())
                .put("demuxCorrupted", s.demuxCorrupted).put("demuxDiscontinuity", s.demuxDiscontinuity)
                .put("decodedVideo", s.decodedVideo).put("decodedAudio", s.decodedAudio)
                .put("displayedPictures", s.displayedPictures).put("lostPictures", s.lostPictures).toString()
        } finally { media.release() }
    }
    override suspend fun equalizerPresets(textureId: Long) = use(textureId) {
        val names = JSONArray()
        repeat(MediaPlayer.Equalizer.getPresetCount()) { i -> names.put(MediaPlayer.Equalizer.getPresetName(i)) }
        names.toString()
    }
    override suspend fun setEqualizerPreset(preset: Long, textureId: Long) = use(textureId) {
        require(preset >= -1 && preset < MediaPlayer.Equalizer.getPresetCount())
        it.setEqualizer(if (preset < 0) null else MediaPlayer.Equalizer.createFromPreset(preset.toInt()))
    }
    override suspend fun openMedia(sourceJson: String, autoplay: Boolean, textureId: Long) = command(textureId) {
        val p = player(textureId)
        p.cancelRecovery()
        withContext(Dispatchers.IO) {
            val spec = JSONObject(sourceJson)
            source(p, spec.getString("uri"), spec.getString("path"), spec.getJSONArray("options"))
            if (autoplay) p.mediaPlayer.play()
        }
    }
    override suspend fun seekFast(milliseconds: Long, textureId: Long) = use(textureId) { it.setTime(milliseconds, true); Unit }
    override suspend fun seekPositionFast(position: Double, textureId: Long) = use(textureId) { it.setPosition(position.toFloat(), true) }
    override suspend fun setRecording(enabled: Boolean, directory: String, textureId: Long) = command(textureId) {
        player(textureId).record(if (enabled) File(directory) else null)
    }
    override suspend fun snapshot(target: String, textureId: Long) = command(textureId) {
        val p = player(textureId)
        val surface = p.producer.surface
        val width = p.width
        val height = p.height
        check(surface.isValid && width > 1 && height > 1)
        withContext(Dispatchers.IO) {
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            val copied = CompletableDeferred<Int>()
            PixelCopy.request(surface, bitmap, { copied.complete(it) }, Handler(Looper.getMainLooper()))
            // PixelCopy owns the bitmap until its callback.
            try {
                withTimeout(5000) { check(copied.await() == PixelCopy.SUCCESS) { "Frame unavailable" } }
                File(target).outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
            } finally {
                copied.invokeOnCompletion { bitmap.recycle() }
            }
        }
    }

    private inner class Player(
        val producer: TextureRegistry.SurfaceProducer,
        val libVlc: LibVLC,
        val mediaPlayer: MediaPlayer,
    ) : TextureRegistry.SurfaceProducer.Callback {
        val commands = Mutex()
        private var surfaceVersion = 0L
        private var interruptedPlayback: Pair<Int, Long>? = null
        fun cancelRecovery() { interruptedPlayback = null }
        private var storageJob: Job? = null

        private var recording: RecordingOutput? = null

        suspend fun record(folder: File?): Boolean {
            if (folder != null) {
                check(recording == null) { "Recording already active" }
                val output = RecordingOutput(folder)
                val accepted = withContext(Dispatchers.IO) {
                    require(folder.isAbsolute && folder.isDirectory && folder.canWrite() && folder.usableSpace > RECORD_RESERVE) {
                        "Recording directory unavailable or low on space"
                    }
                    check(mediaPlayer.isPlaying) { "Playback is not running" }
                    var started = false
                    try {
                        output.start()
                        started = mediaPlayer.record(output.staging.path, true)
                        started
                    } finally {
                        if (!started) output.close()
                    }
                }
                if (!accepted) return false
                recording = output
                watchStorage(folder)
                emit(PlayerEvent(type = MediaPlayer.Event.RecordChanged.toLong(), recording = true))
                return true
            }
            val output = recording ?: return false
            watchStorage(null)
            recording = null
            val path = withContext(Dispatchers.IO) {
                output.use {
                    if (!mediaPlayer.record(null, false)) return@withContext null
                    it.publish()
                }
            } ?: return false
            emit(PlayerEvent(type = MediaPlayer.Event.RecordChanged.toLong(), recording = false, recordPath = path))
            return true
        }

        private fun watchStorage(folder: File?) {
            storageJob?.cancel()
            storageJob = null
            if (folder == null) return
            storageJob = scope.launch {
                while (isActive) {
                    delay(2000)
                    if (withContext(Dispatchers.IO) { folder.usableSpace > RECORD_RESERVE }) continue
                    commands.withLock {
                        ensureActive()
                        if (!closed) {
                            emit(PlayerEvent(type = 0x201L, error = "Recording storage unavailable or low"))
                            val output = recording
                            recording = null
                            withContext(Dispatchers.IO) { output.use { mediaPlayer.record(null, false) } }
                        }
                    }
                    break
                }
            }
        }

        var width = 1
        var height = 1
        var scaleType = 0L
        var closed = false
        private var boundSurface: Surface? = null
        private var pendingTime: PlayerEvent? = null
        private var pendingPosition: PlayerEvent? = null
        private var pendingBuffering: PlayerEvent? = null
        private var lastProgress = 0L
        private var rebinding = false
        private var playingAfterRebind: CompletableDeferred<Unit>? = null
        private var pausedAfterRebind: CompletableDeferred<Unit>? = null
        private var flushJob: Job? = null
        // One latest pending value per native event type bounds memory even
        // while Dart is paused, preserving terminal/error events independently.
        private val pendingEvents = linkedMapOf<Long, PlayerEvent>()
        private val wakeup = kotlinx.coroutines.channels.Channel<Unit>(kotlinx.coroutines.channels.Channel.CONFLATED)
        private val eventJob = scope.launch {
            for (ignored in wakeup) {
                while (pendingEvents.isNotEmpty() && !closed && attached) {
                    val event = pendingEvents.remove(pendingEvents.keys.first())!!
                    try {
                        VlcPlayerEventsApiRegistrar().getInstance(binding)?.onEvent(producer.id(), event)
                    } catch (error: Exception) {
                        if (!closed && attached) {
                            android.util.Log.e("VlcFlutter", "Native player event delivery failed", error)
                        }
                    }
                }
            }
        }

        init {
            mediaPlayer.setEventListener { event ->
                if (closed) return@setEventListener
                if (event.type == MediaPlayer.Event.Playing) playingAfterRebind?.complete(Unit)
                if (event.type == MediaPlayer.Event.Paused) pausedAfterRebind?.complete(Unit)
                if (event.type == MediaPlayer.Event.EncounteredError) {
                    val error = FlutterError("libvlc", "Video output could not be restarted")
                    playingAfterRebind?.completeExceptionally(error)
                    pausedAfterRebind?.completeExceptionally(error)
                }
                if (rebinding) when (event.type) {
                        MediaPlayer.Event.Opening, MediaPlayer.Event.Playing, MediaPlayer.Event.Paused,
                        MediaPlayer.Event.Stopped, MediaPlayer.Event.EndReached -> return@setEventListener
                }
                // The adapter confirms start on acceptance and completion on CLOSE_WRITE.
                if (event.type == MediaPlayer.Event.RecordChanged) return@setEventListener
                when (event.type) {
                    MediaPlayer.Event.EndReached, MediaPlayer.Event.EncounteredError,
                    MediaPlayer.Event.Stopped -> recording?.let { output ->
                        watchStorage(null)
                        recording = null
                        scope.launch(Dispatchers.IO) { output.close() }
                    }
                }
                val kind = event.type.toLong()
                val e = when (event.type) {
                    MediaPlayer.Event.Buffering -> PlayerEvent(type = kind, buffering = event.buffering.toDouble())
                    MediaPlayer.Event.TimeChanged -> PlayerEvent(type = kind, time = event.timeChanged)
                    MediaPlayer.Event.PositionChanged -> PlayerEvent(type = kind, position = event.positionChanged.toDouble())
                    MediaPlayer.Event.LengthChanged -> PlayerEvent(type = kind, length = event.lengthChanged)
                    MediaPlayer.Event.Vout -> PlayerEvent(type = kind, voutCount = event.voutCount.toLong())
                    MediaPlayer.Event.SeekableChanged -> PlayerEvent(type = kind, seekable = event.seekable)
                    MediaPlayer.Event.PausableChanged -> PlayerEvent(type = kind, pausable = event.pausable)
                    MediaPlayer.Event.ESAdded, MediaPlayer.Event.ESDeleted, MediaPlayer.Event.ESSelected -> PlayerEvent(
                        type = kind, esType = event.esChangedType.toLong(), esId = event.esChangedID.toLong(), trackId = event.esChangedID.toString())
                    MediaPlayer.Event.EncounteredError -> PlayerEvent(type = kind, error = "LibVLC could not play this media")
                    else -> PlayerEvent(type = kind)
                }
                when (event.type) {
                    MediaPlayer.Event.TimeChanged -> pendingTime = e
                    MediaPlayer.Event.PositionChanged -> pendingPosition = e
                    MediaPlayer.Event.Buffering -> pendingBuffering = e
                    else -> { flushProgress(); emit(e); return@setEventListener }
                }
                val delayMs = (100 - (SystemClock.uptimeMillis() - lastProgress)).coerceAtLeast(0)
                if (delayMs == 0L) flushProgress()
                else if (flushJob == null) flushJob = scope.launch { delay(delayMs); flushJob = null; flushProgress() }
            }
        }

        fun sizeChanged() = emit(PlayerEvent(type = 0x200L, videoWidth = width.toLong(), videoHeight = height.toLong()))

        private fun emit(event: PlayerEvent) {
            if (closed || !attached) return
            pendingEvents.remove(event.type)
            pendingEvents[event.type] = event
            wakeup.trySend(Unit)
        }
        private fun flushProgress() {
            flushJob?.cancel(); flushJob = null
            pendingTime?.let { emit(it) }; pendingTime = null
            pendingPosition?.let { emit(it) }; pendingPosition = null
            pendingBuffering?.let { emit(it) }; pendingBuffering = null
            lastProgress = SystemClock.uptimeMillis()
        }
        suspend fun attach() {
            if (closed) return
            val version = surfaceVersion
            val surface = producer.surface
            if (mediaPlayer.vlcVout.areViewsAttached() && boundSurface === surface) return
            val oldOutput = mediaPlayer.vlcVout.areViewsAttached()
            val state = interruptedPlayback?.first ?: withContext(Dispatchers.IO) { mediaPlayer.playerState }
            if (version != surfaceVersion || !surface.isValid || !attached) return
            val restart = oldOutput && state in 1..4
            var time = interruptedPlayback?.second ?: -1L
            rebinding = restart
            try {
                if (restart) {
                    withContext(Dispatchers.IO) {
                        if (mediaPlayer.isSeekable) time = mediaPlayer.time
                        // LibVLC 4 can retain its old GLES window after a track
                        // unselect/reselect. Stop while that Surface is valid,
                        // before replacing it, to release the complete output.
                        mediaPlayer.stop()
                    }
                }
                if (version != surfaceVersion || !surface.isValid || !attached) {
                    if (restart) interruptedPlayback = state to time
                    return
                }
                if (mediaPlayer.vlcVout.areViewsAttached()) mediaPlayer.vlcVout.detachViews()
                boundSurface = surface
                mediaPlayer.vlcVout.setVideoSurface(surface, null)
                mediaPlayer.vlcVout.setWindowSize(width, height)
                // There is no SurfaceView layout for Flutter to apply. Let VLC
                // handle crop, scaling and subtitles in its own GPU output.
                mediaPlayer.vlcVout.attachViews()
                if (restart || interruptedPlayback != null) {
                    interruptedPlayback = null
                    val playing = CompletableDeferred<Unit>()
                    playingAfterRebind = playing
                    withContext(Dispatchers.IO) { mediaPlayer.play() }
                    withTimeout(10000) { playing.await() }
                    withContext(Dispatchers.IO) { if (time >= 0) mediaPlayer.setTime(time) }
                    if (state == 4) {
                        val paused = CompletableDeferred<Unit>()
                        pausedAfterRebind = paused
                        withContext(Dispatchers.IO) { mediaPlayer.pause() }
                        withTimeout(5000) { paused.await() }
                    }
                    emit(PlayerEvent(type = if (state == 4) MediaPlayer.Event.Paused.toLong() else MediaPlayer.Event.Playing.toLong()))
                }
            } finally {
                rebinding = false
                playingAfterRebind = null
                pausedAfterRebind = null
            }
        }
        override fun onSurfaceAvailable() {
            scope.launch {
                commands.withLock {
                    if (!closed && attached) try {
                        attach()
                    } catch (error: Exception) {
                        ensureActive()
                        emit(PlayerEvent(type = MediaPlayer.Event.EncounteredError.toLong(),
                            error = "Surface recovery failed: ${error.message}"))
                    }
                }
            }
        }
        override fun onSurfaceCleanup() {
            surfaceVersion++
            playingAfterRebind?.completeExceptionally(IllegalStateException("Surface invalidated"))
            pausedAfterRebind?.completeExceptionally(IllegalStateException("Surface invalidated"))
            // Surface ownership remains with Flutter; stop using it before it is destroyed.
            if (!closed && mediaPlayer.vlcVout.areViewsAttached()) mediaPlayer.vlcVout.detachViews()
            boundSurface = null
        }
        fun applyScale() {
            mediaPlayer.aspectRatio = when (scaleType) {
                2L -> "$width:$height"
                3L -> "16:9"
                4L -> "4:3"
                else -> null
            }
            mediaPlayer.scale = if (scaleType == 5L) 1f else 0f
            mediaPlayer.displayFit = when (scaleType) { 1L -> 2; 5L -> 0; else -> 1 }
        }
        suspend fun close() {
            if (closed) return
            closed = true
            watchStorage(null)
            flushJob?.cancel()
            wakeup.close(); eventJob.cancelAndJoin(); pendingEvents.clear()
            producer.setCallback(null)
            mediaPlayer.setEventListener(null)
            // Finish decoding while its Surface is still valid. AWindow's
            // detachViews can wait for vouts, so stop on the I/O dispatcher first.
            withContext(NonCancellable + Dispatchers.IO) { mediaPlayer.stop() }
            if (mediaPlayer.vlcVout.areViewsAttached()) mediaPlayer.vlcVout.detachViews()
            boundSurface = null
            withContext(NonCancellable + Dispatchers.IO) {
                recording?.close()
                recording = null
                mediaPlayer.release()
                libVlc.release()
            }
            producer.release()
        }
    }
}

/** MediaPlayer.setScale normally delegates to a VLCVideoLayout helper, which an
 * external Surface does not have. Use the supported protected native setter. */
private class TextureMediaPlayer(vlc: LibVLC) : MediaPlayer(vlc) {
    override fun setScale(scale: Float) { setNativeScale(scale) }
}

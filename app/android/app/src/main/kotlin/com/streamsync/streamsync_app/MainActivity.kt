package com.streamsync.streamsync_app

import android.content.Intent
import android.os.Bundle
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.ArrayDeque

/**
 * audio_service keeps the Flutter engine (and the Dart isolate) cached after
 * the activity is destroyed. When a deep link then starts a new activity, Dart
 * never runs `main()` again and Flutter only forwards the new intent through
 * `onNewIntent` - not for the activity that the link just created. app_links
 * reads that intent on attach, but a cold engine race has been observed where
 * it is missed. Forward the intent ourselves so the invite cannot be dropped.
 */
class MainActivity : AudioServiceActivity() {
    private var launchLink: String? = null

    companion object {
        private const val METHOD_CHANNEL = "streamsync/deeplink"
        private const val EVENT_CHANNEL = "streamsync/deeplink/events"
        private const val MAX_PENDING_LINKS = 10

        private val pendingLinks = ArrayDeque<String>()
        private var linkSink: EventChannel.EventSink? = null

        private fun pushLink(link: String) {
            val sink = linkSink
            if (sink != null) {
                try {
                    sink.success(link)
                    return
                } catch (_: Exception) {
                    linkSink = null
                }
            }
            if (pendingLinks.size >= MAX_PENDING_LINKS) {
                pendingLinks.removeFirst()
            }
            pendingLinks.addLast(link)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        val flags = intent?.flags ?: 0
        val launchedFromHistory =
            (flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) ==
                Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY
        // Recents (and state restores) must not replay an old invite.
        if (savedInstanceState == null && !launchedFromHistory) {
            launchLink = intent?.dataString
        }
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "getLaunchLink") {
                    result.success(launchLink)
                    launchLink = null
                } else {
                    result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(
                object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                        linkSink = events
                        while (pendingLinks.isNotEmpty()) {
                            events.success(pendingLinks.removeFirst())
                        }
                    }

                    override fun onCancel(arguments: Any?) {
                        linkSink = null
                    }
                },
            )

        // On a warm engine Dart is already listening, so deliver the intent
        // that started this activity immediately. On a cold start this queues
        // until InviteLinkInbox subscribes.
        launchLink?.let { link ->
            launchLink = null
            pushLink(link)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        intent.dataString?.let { pushLink(it) }
    }
}

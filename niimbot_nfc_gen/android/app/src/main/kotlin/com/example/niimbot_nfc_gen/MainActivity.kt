package com.example.niimbot_nfc_gen

import android.nfc.NfcAdapter
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import im.nfc.flutter_nfc_kit.FlutterNfcKitPlugin

/**
 * Holds NFC reader mode for as long as this activity is in the foreground.
 *
 * flutter_nfc_kit's poll()/finish() lifecycle otherwise leaves a window where
 * Android falls back to default tag dispatch and another NFC-capable app can
 * open. The proven reference app avoids this by holding reader mode onResume.
 *
 * This activity owns the reader callback and forwards discoveries through the
 * plugin's public handleTag(). Dart consumes tagStream and uses the plugin's
 * transceive()/finish(), so one TagTechnology instance is used throughout.
 */
class MainActivity : FlutterActivity() {

    private var nfcAdapter: NfcAdapter? = null
    private var activityResumed = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        nfcAdapter = NfcAdapter.getDefaultAdapter(this)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "niimbot_nfc_gen/reader_guard",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "restore" -> {
                    // flutter_nfc_kit disables reader mode in finish(). Re-arm the
                    // foreground guard immediately so Android cannot dispatch a tag
                    // that is still touching the phone.
                    enableReaderMode()
                    result.success(null)
                }
                "restart" -> {
                    // A tag already inside the RF field does not necessarily produce
                    // another discovery callback. Restart atomically on the UI thread
                    // so every scan gets a fresh callback without a system-dispatch
                    // window in between.
                    restartReaderMode()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onResume() {
        super.onResume()
        activityResumed = true
        enableReaderMode()
    }

    override fun onPause() {
        activityResumed = false
        nfcAdapter?.disableReaderMode(this)
        super.onPause()
    }

    private fun restartReaderMode() {
        if (!activityResumed) return
        val adapter = nfcAdapter ?: return
        adapter.disableReaderMode(this)
        enableReaderMode()
    }

    /**
     * Reader mode swallows the tap so the system does not try to dispatch it.
     * Forwarding through the plugin's public handleTag() also initializes the
     * exact TagTechnology instance used by its transceive() implementation.
     */
    private fun enableReaderMode() {
        // A Dart future can complete after onPause(). Never re-enable NFC while
        // another activity is in the foreground.
        if (!activityResumed) return
        val adapter = nfcAdapter ?: return
        val options = Bundle().apply {
            // On some phones the presence check re-activates the tag; without it
            // the tag will not respond at all. Same value as the reference app.
            putInt(NfcAdapter.EXTRA_READER_PRESENCE_CHECK_DELAY, 5000)
        }
        adapter.enableReaderMode(
            this,
            { tag -> FlutterNfcKitPlugin.handleTag(tag) },
            NfcAdapter.FLAG_READER_NFC_A or
                NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK or
                NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS,
            options,
        )
    }
}
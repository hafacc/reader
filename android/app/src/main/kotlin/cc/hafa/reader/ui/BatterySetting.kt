package cc.hafa.reader.ui

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.PowerManager
import android.provider.Settings

/** Whether Android's battery optimization applies to the app, so it may hold back background checks. */
fun isBatteryOptimized(context: Context): Boolean =
    context.getSystemService(PowerManager::class.java)?.isIgnoringBatteryOptimizations(context.packageName) == false

/**
 * Open the app's own page in Android's settings, whose battery entry has the
 * unrestricted choice, or the list of battery-optimized apps where there is no
 * such page. Returns false when neither opens.
 */
fun openBatterySetting(context: Context): Boolean =
    listOf(
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)),
        Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS),
    ).any { intent ->
        try {
            context.startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }

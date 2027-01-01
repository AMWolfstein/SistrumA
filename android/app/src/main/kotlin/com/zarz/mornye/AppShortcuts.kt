package com.zarz.mornye

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat

/** The menu shown when the app's icon is held, named in the app's language. */
internal object AppShortcuts {
    private const val PREFS = "app_shortcuts"

    private val icons = mapOf(
        "shuffle" to R.drawable.ic_shortcut_shuffle,
        "loved" to R.drawable.ic_shortcut_loved,
        "search" to R.drawable.ic_shortcut_search,
    )

    /** Stores the [titles] Dart sent, by action id, and shows them. */
    fun publish(context: Context, titles: Map<*, *>?) {
        val edit = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        for (id in AppActionBridge.ids) (titles?.get(id) as? String)?.let { edit.putString(id, it) }
        edit.apply()
        refresh(context)
    }

    /**
     * Ties the shortcuts to the launcher entry in use: Android drops those of
     * an entry that a change of the app icon turned off.
     */
    fun refresh(context: Context) {
        val titles = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val entry = context.packageManager.getLaunchIntentForPackage(context.packageName)?.component ?: return
        try {
            val shortcuts = AppActionBridge.ids.mapNotNull { id ->
                val title = titles.getString(id, null) ?: return@mapNotNull null
                ShortcutInfoCompat.Builder(context, id)
                    .setShortLabel(title)
                    .setIcon(IconCompat.createWithResource(context, icons.getValue(id)))
                    .setActivity(ComponentName(context.packageName, entry.className))
                    .setIntent(appActionIntent(context, id))
                    .build()
            }.take(ShortcutManagerCompat.getMaxShortcutCountPerActivity(context))
            if (shortcuts.isNotEmpty()) ShortcutManagerCompat.setDynamicShortcuts(context, shortcuts)
        } catch (error: Exception) {
            // A launcher change can lock the shortcut service for a moment.
            android.util.Log.w("AppShortcuts", "Could not publish shortcuts", error)
        }
    }
}

/** Opens the app and runs the action [id] there. */
internal fun appActionIntent(context: Context, id: String): Intent =
    Intent("com.zarz.mornye.action.APP_ACTION")
        .setClass(context, MornyeActivity::class.java)
        .putExtra(AppActionBridge.EXTRA_ACTION, id)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

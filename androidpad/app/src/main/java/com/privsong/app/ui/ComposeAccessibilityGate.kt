package com.privsong.app.ui

import android.accessibilityservice.AccessibilityServiceInfo
import android.app.Activity
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityManager
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import java.lang.reflect.Field

/**
 * Compose rebuilds and diffs its whole semantics tree after every frame whenever any accessibility
 * service is on. The Tmall Genie always runs one — 浮球助手, a floating back button that cannot read
 * window content — so every scrolled frame paid for a tree nobody reads: well over a second of
 * main-thread time across a few swipes of the song list, most of its dropped frames.
 *
 * While no enabled service can retrieve window content and touch exploration is off, this empties
 * the service list Compose's delegate checks. When that changes (TalkBack switched on) Compose's own
 * listeners refill the list and this leaves it alone. Any reflection failure just leaves Compose as
 * it is. The field names are kept in proguard-rules.pro.
 */
internal object ComposeAccessibilityGate {
    private val fields: Pair<Field, Field>? by lazy {
        runCatching {
            val view = Class.forName("androidx.compose.ui.platform.AndroidComposeView")
            val delegateField = view.getDeclaredField("composeAccessibilityDelegate").apply { isAccessible = true }
            val servicesField = delegateField.type.getDeclaredField("enabledServices").apply { isAccessible = true }
            delegateField to servicesField
        }.getOrNull()
    }

    fun install(activity: Activity, owner: LifecycleOwner) {
        val am = activity.getSystemService(AccessibilityManager::class.java) ?: return
        val decor = activity.window.decorView
        // Compose's listeners run first (registered earlier), then this re-applies on the next loop.
        val apply = { decor.post { if (readersAbsent(am)) silence(decor) } }
        val stateListener = AccessibilityManager.AccessibilityStateChangeListener { apply() }
        val touchListener = AccessibilityManager.TouchExplorationStateChangeListener { apply() }
        owner.lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onCreate(owner: LifecycleOwner) {
                am.addAccessibilityStateChangeListener(stateListener)
                am.addTouchExplorationStateChangeListener(touchListener)
            }
            override fun onStart(owner: LifecycleOwner) { apply() }
            override fun onDestroy(owner: LifecycleOwner) {
                am.removeAccessibilityStateChangeListener(stateListener)
                am.removeTouchExplorationStateChangeListener(touchListener)
            }
        })
    }

    private fun readersAbsent(am: AccessibilityManager): Boolean =
        am.isEnabled && !am.isTouchExplorationEnabled &&
            am.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK).none {
                it.capabilities and AccessibilityServiceInfo.CAPABILITY_CAN_RETRIEVE_WINDOW_CONTENT != 0
            }

    private fun silence(view: View) {
        val (delegateField, servicesField) = fields ?: return
        if (delegateField.declaringClass.isInstance(view)) {
            runCatching { delegateField.get(view)?.let { servicesField.set(it, emptyList<AccessibilityServiceInfo>()) } }
        } else if (view is ViewGroup) {
            for (i in 0 until view.childCount) silence(view.getChildAt(i))
        }
    }
}

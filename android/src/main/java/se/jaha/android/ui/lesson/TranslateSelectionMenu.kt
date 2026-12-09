package se.jaha.android.ui.lesson

import android.os.Handler
import android.os.Looper
import androidx.compose.foundation.text.contextmenu.builder.item
import androidx.compose.foundation.text.contextmenu.data.TextContextMenuItem
import androidx.compose.foundation.text.contextmenu.data.TextContextMenuKeys
import androidx.compose.foundation.text.contextmenu.data.TextContextMenuSession
import androidx.compose.foundation.text.contextmenu.modifier.appendTextContextMenuComponents
import androidx.compose.foundation.text.contextmenu.modifier.filterTextContextMenuComponents
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager

private object TranslateKey

/**
 * Selection menu for lesson text: Kopiera plus Översätt. Compose 1.9 shows its own
 * text context menu and no longer asks LocalTextToolbar, so the items are added here.
 * The item API does not expose the selected text, so Översätt runs the menu's own
 * Copy action and reads the clipboard once the copy has landed.
 */
@Composable
fun Modifier.translateSelectionMenu(onTranslate: (String) -> Unit): Modifier {
    val clipboard = LocalClipboardManager.current
    val holder = remember { arrayOfNulls<(TextContextMenuSession.() -> Unit)>(1) }
    val handler = remember { Handler(Looper.getMainLooper()) }
    return this
        .filterTextContextMenuComponents { component ->
            val isCopy = component.key == TextContextMenuKeys.CopyKey
            if (isCopy && component is TextContextMenuItem) holder[0] = component.onClick
            isCopy || component.key == TranslateKey
        }
        .appendTextContextMenuComponents {
            item(key = TranslateKey, label = "Översätt") {
                val copy = holder[0]
                if (copy != null) {
                    copy(this)
                    handler.postDelayed({ clipboard.getText()?.text?.let(onTranslate) }, 150)
                }
                close()
            }
        }
}

/**
 * SelectionContainer with the Kopiera/Översätt menu. After Översätt the container is
 * recreated so the selection and its menu go away (Copy alone keeps the selection).
 * Keep scroll state outside [content]: it is recreated with the container.
 */
@Composable
fun TranslatableSelection(
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onTranslate: (String) -> Unit,
    content: @Composable () -> Unit,
) {
    var generation by remember { mutableIntStateOf(0) }
    key(generation) {
        val menu = if (enabled) {
            Modifier.translateSelectionMenu { text ->
                onTranslate(text)
                generation++
            }
        } else {
            Modifier.filterTextContextMenuComponents { it.key == TextContextMenuKeys.CopyKey }
        }
        SelectionContainer(modifier.then(menu), content = content)
    }
}

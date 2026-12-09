package se.jaha.android.ui.words

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import se.jaha.android.AppContainer
import se.jaha.android.data.PracticeStatus
import se.jaha.android.data.VocabularySummary
import se.jaha.android.ui.lesson.LoadingStrip
import se.jaha.android.ui.theme.AmberReadout
import se.jaha.android.ui.theme.Retro
import se.jaha.android.ui.theme.RetroFont
import se.jaha.android.ui.theme.RetroKey
import se.jaha.android.ui.theme.RetroKeyTint
import se.jaha.android.ui.theme.Wordmark
import se.jaha.android.ui.theme.digitsStyle
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** Ord tab (iOS `VocabularyHomeView`): NY ÖVNING plus the history of practices. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WordsScreen(container: AppContainer, onOpenPractice: (String) -> Unit) {
    val repo = container.vocabulary
    val practices by repo.practices.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var loading by remember { mutableStateOf(false) }
    var generating by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    fun refresh() {
        if (loading) return
        loading = true
        scope.launch {
            try {
                repo.refresh()
                error = null
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                error = "Kunde inte hämta övningarna."
            } finally {
                loading = false
            }
        }
    }

    LifecycleResumeEffect(Unit) {
        refresh()
        onPauseOrDispose { }
    }

    PullToRefreshBox(isRefreshing = loading && practices.isNotEmpty(), onRefresh = ::refresh, modifier = Modifier.fillMaxSize()) {
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item { Wordmark(34.sp, Modifier.padding(bottom = 2.dp)) }
            item {
                RetroKey(
                    if (generating) "Skapar övning…" else "+ Ny övning",
                    onClick = {
                        generating = true
                        error = null
                        scope.launch {
                            try {
                                onOpenPractice(repo.create().id)
                            } catch (e: CancellationException) {
                                throw e
                            } catch (_: Exception) {
                                error = "Övningen kunde inte skapas. Försök igen."
                                runCatching { repo.refresh() }
                            } finally {
                                generating = false
                            }
                        }
                    },
                    modifier = Modifier.fillMaxWidth().padding(bottom = 6.dp),
                    tint = RetroKeyTint.Accent,
                    enabled = !generating,
                    height = 68.dp,
                    titleSize = 17.sp,
                )
            }
            if (generating) item { LoadingStrip("Skriver fem meningar…") }
            error?.let { message ->
                item {
                    BasicText(
                        message,
                        style = RetroFont.reading(13.sp, color = Retro.paper),
                        modifier = Modifier.fillMaxWidth().background(Retro.accent.copy(alpha = 0.85f), RoundedCornerShape(6.dp)).padding(10.dp),
                    )
                }
            }
            when {
                practices.isEmpty() && loading -> item { AmberReadout("LADDAR…", Modifier.padding(top = 60.dp), size = 13.sp) }
                practices.isEmpty() -> item {
                    BasicText(
                        "Inga övningar ännu. Tryck på NY ÖVNING för fem meningar att översätta.",
                        style = RetroFont.label(13.sp, color = Retro.labelOnDarkSoft).copy(textAlign = TextAlign.Center),
                        modifier = Modifier.fillMaxWidth().padding(top = 50.dp, start = 20.dp, end = 20.dp),
                    )
                }
                else -> items(practices, key = { it.id }) { practice ->
                    PracticeSlip(practice, onClick = { onOpenPractice(practice.id) })
                }
            }
        }
    }
}

private val dayFormat = DateTimeFormatter.ofPattern("d MMM", Locale.forLanguageTag("sv-SE"))
private val timeFormat = DateTimeFormatter.ofPattern("HH:mm")

private fun parseTime(value: String) = runCatching { OffsetDateTime.parse(value).toInstant() }
    .recoverCatching { Instant.parse(value) }
    .getOrNull()
    ?.atZone(ZoneId.systemDefault())

/** A practice printed as an adding-machine slip: date, score, stamp. */
@Composable
private fun PracticeSlip(practice: VocabularySummary, onClick: () -> Unit) {
    val time = remember(practice.createdAt) { parseTime(practice.createdAt) }
    val shape = RoundedCornerShape(3.dp)
    Row(
        Modifier
            .fillMaxWidth()
            .shadow(3.dp, shape)
            .background(Retro.paper, shape)
            .clickable(onClick = onClick)
            .padding(end = 16.dp, top = 12.dp, bottom = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.padding(start = 9.dp), verticalArrangement = Arrangement.spacedBy(9.dp)) {
            repeat(3) { Box(Modifier.size(7.dp).background(Retro.paperShade, RoundedCornerShape(50))) }
        }
        Column(Modifier.padding(start = 10.dp).width(70.dp)) {
            BasicText(time?.format(dayFormat)?.uppercase()?.trimEnd('.') ?: "–", style = digitsStyle(14.sp, Retro.ink))
            BasicText(time?.format(timeFormat) ?: "", style = digitsStyle(11.sp, Retro.inkSoft))
        }
        AmberReadout("${practice.answeredCount}/5", size = 16.sp)
        Spacer(Modifier.weight(1f))
        PracticeStamp(practice.status)
    }
}

@Composable
private fun PracticeStamp(status: String) {
    val (title, color) = when (status) {
        PracticeStatus.COMPLETED -> "GODKÄND" to Retro.olive
        PracticeStatus.ACTIVE, PracticeStatus.GENERATING -> "PÅGÅR" to Retro.inkAccent
        PracticeStatus.ABANDONED -> "AVBRUTEN" to Retro.inkSoft
        else -> "FEL" to Retro.inkSoft
    }
    BasicText(
        title,
        style = RetroFont.label(11.sp, color = color),
        modifier = Modifier
            .rotate(-7f)
            .border(1.5.dp, color, RoundedCornerShape(3.dp))
            .padding(horizontal = 8.dp, vertical = 4.dp)
            .background(Color.Transparent),
    )
}

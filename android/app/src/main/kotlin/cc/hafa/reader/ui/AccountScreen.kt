package cc.hafa.reader.ui

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Logout
import androidx.compose.material.icons.outlined.Cloud
import androidx.compose.material.icons.outlined.CloudDone
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.CloudSync
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material.icons.outlined.SyncProblem
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cc.hafa.reader.R
import cc.hafa.reader.core.SITE_URL
import cc.hafa.reader.core.sync.AccountProvider
import cc.hafa.reader.core.sync.ConnectProblem
import cc.hafa.reader.core.sync.RETENTION_CHOICES
import cc.hafa.reader.core.sync.RetentionDays
import cc.hafa.reader.core.sync.SignInProblem
import cc.hafa.reader.core.sync.SyncReport
import cc.hafa.reader.core.sync.SyncStatus
import cc.hafa.reader.core.sync.SyncUi
import cc.hafa.reader.core.sync.accountInitial
import cc.hafa.reader.core.sync.avatarPhotoAddress
import cc.hafa.reader.sync.SyncConfig
import coil3.compose.AsyncImage
import java.text.NumberFormat

// the status dot's pulse, as on the web: down to this opacity and back over the whole time
private const val PULSE_ALPHA = 0.45f
private const val PULSE_MS = 1400
private const val AVATAR_WEIGHT = 650
private const val DISABLED_ALPHA = 0.6f

// Google's and Apple's buttons: one size, the title 43% of the height, as Apple's guidelines ask, and Apple's artwork
// (31 by 44) as tall as the button.
private val PROVIDER_WIDTH = 196.dp
private val PROVIDER_HEIGHT = 36.dp
private val PROVIDER_TITLE = 15.5.dp
private val PROVIDER_LOGO_WIDTH = PROVIDER_HEIGHT * 31 / 44
private const val MAX_PROVIDER_SCALE = 1.5f

// CSS ease-in-out
private val EASE_IN_OUT = CubicBezierEasing(0.42f, 0f, 0.58f, 1f)

/** Words for a sync status; signed out reads as the way to sign in. */
@Composable
fun syncStatusText(status: SyncStatus): String =
    stringResource(
        when (status) {
            SyncStatus.Off -> R.string.sync_sign_in
            SyncStatus.Connecting -> R.string.sync_connecting
            SyncStatus.Syncing -> R.string.sync_syncing
            SyncStatus.Synced -> R.string.sync_synced
            SyncStatus.Offline -> R.string.sync_offline
            SyncStatus.Error -> R.string.sync_error
            SyncStatus.Waiting -> R.string.sync_waiting
        },
    )

/** A cloud for a sync status. */
@Composable
fun SyncStatusIcon(status: SyncStatus, tint: Color, size: Dp) {
    val icon = when (status) {
        SyncStatus.Connecting, SyncStatus.Syncing -> Icons.Outlined.CloudSync
        SyncStatus.Synced -> Icons.Outlined.CloudDone
        SyncStatus.Offline -> Icons.Outlined.CloudOff
        SyncStatus.Error -> Icons.Outlined.SyncProblem
        SyncStatus.Off, SyncStatus.Waiting -> Icons.Outlined.Cloud
    }
    Icon(icon, null, tint = tint, modifier = Modifier.size(size))
}

/** The color of a sync status's dot and icon: green synced, blue at work, amber needing attention, gray otherwise. */
@Composable
fun syncStatusColor(status: SyncStatus): Color {
    val colors = ReaderTheme.colors
    return when (status) {
        SyncStatus.Synced -> colors.ok
        SyncStatus.Syncing, SyncStatus.Connecting -> colors.accent
        SyncStatus.Error, SyncStatus.Waiting -> colors.star
        SyncStatus.Offline, SyncStatus.Off -> colors.muted
    }
}

/**
 * The signed-in account as a round badge: its photo, over its letter, or a
 * person when it has neither, which shows while the photo loads, when there is
 * none or when it fails; with a dot for the sync status, pulsing while at
 * work. [large] is the account screen's size, set against the panel.
 */
@Composable
fun AccountAvatar(report: SyncReport, large: Boolean = false) {
    val colors = ReaderTheme.colors
    val status = report.status
    val size = if (large) 40.dp else 22.dp
    val dotSize = if (large) 13.dp else 9.dp
    val dotOffset = if (large) 1.dp else 2.dp
    val pulsing = animationsOn() && (status == SyncStatus.Syncing || status == SyncStatus.Connecting)
    val dotAlpha = if (pulsing) {
        val pulse = rememberInfiniteTransition(label = "sync dot")
        pulse.animateFloat(
            initialValue = 1f,
            targetValue = PULSE_ALPHA,
            animationSpec = infiniteRepeatable(tween(PULSE_MS / 2, easing = EASE_IN_OUT), RepeatMode.Reverse),
            label = "sync dot alpha",
        ).value
    } else {
        1f
    }
    Box(Modifier.size(size)) {
        Box(
            Modifier
                .size(size)
                .clip(CircleShape)
                .background(colors.accent),
            contentAlignment = Alignment.Center,
        ) {
            val initial = accountInitial(report.email, report.name)
            if (initial.isEmpty()) {
                Icon(Icons.Outlined.Person, null, tint = colors.page, modifier = Modifier.size(size * 2 / 3))
            } else {
                Text(
                    initial,
                    color = colors.page,
                    fontFamily = PublicSans,
                    fontWeight = FontWeight(AVATAR_WEIGHT),
                    fontSize = with(LocalDensity.current) { (size / 2).toSp() },
                    lineHeight = with(LocalDensity.current) { (size / 2).toSp() },
                )
            }
            val address = avatarPhotoAddress(report.photoUrl, with(LocalDensity.current) { size.roundToPx() })
            if (address.isNotEmpty()) {
                // draws nothing until loaded and on failure, so the letter stays visible then
                AsyncImage(model = address, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.size(size))
            }
        }
        Box(
            Modifier
                .align(Alignment.BottomEnd)
                .offset(dotOffset, dotOffset)
                .size(dotSize)
                .graphicsLayer { alpha = dotAlpha }
                .clip(CircleShape)
                .background(if (large) colors.panel else colors.side)
                .padding(2.dp)
                .clip(CircleShape)
                .background(syncStatusColor(status)),
        )
    }
}

/** Sign-in and sync: signed out, asking what to do with this device's feeds or unsent changes, or signed in; with links to the privacy policy, terms, contact, feedback and the source code. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AccountScreen(viewModel: ReaderViewModel) {
    val colors = ReaderTheme.colors
    val sync by viewModel.syncUi.collectAsStateWithLifecycle()
    val report = sync.report
    var confirming by rememberConfirming()
    // Apple can give neither an email nor a name
    val shownAs = report.email.ifEmpty { report.name }
    val signedInAs = buildAnnotatedString {
        if (shownAs.isEmpty()) {
            append(stringResource(R.string.sync_signed_in_apple))
        } else {
            append(stringResource(R.string.sync_signed_in_as))
            append(" ")
            withStyle(SpanStyle(color = colors.text)) { append(shownAs) }
        }
    }
    LaunchedEffect(Unit) { viewModel.refreshAccount() }
    ReaderScaffold(
        bottomBar = { scrollBehavior -> BackBottomBar(stringResource(R.string.sync_heading), scrollBehavior, viewModel::back) },
    ) { padding ->
        Column(
            Modifier.scrollingScreen(padding),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            if (sync.undecided) {
                Note(signedInAs)
                if (sync.missingFeeds == 0) {
                    SyncStatusLine(report.status)
                    OutlineButton(stringResource(R.string.sync_cancel_sign_in), onClick = viewModel::cancelSignIn)
                } else {
                    val count = NumberFormat.getInstance().format(sync.missingFeeds)
                    Question(pluralStringResource(R.plurals.sync_missing_feeds, sync.missingFeeds, count)) {
                        Button(onClick = viewModel::addLocal, shape = RoundedCornerShape(8.dp)) { Text(stringResource(R.string.sync_missing_add)) }
                        OutlineButton(stringResource(R.string.sync_missing_remove), onClick = viewModel::replaceLocal)
                        OutlineButton(stringResource(R.string.sync_cancel_sign_in), onClick = viewModel::cancelSignIn)
                    }
                }
            } else if (sync.unsent) {
                Note(signedInAs)
                Question(stringResource(R.string.sync_unsent)) {
                    OutlineButton(stringResource(R.string.sync_stay), onClick = viewModel::staySignedIn)
                    WarningButton(stringResource(R.string.sync_sign_out_anyway), onClick = viewModel::signOutAnyway)
                }
            } else if (report.signedIn) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    AccountAvatar(report, large = true)
                    if (shownAs.isEmpty()) {
                        Text(signedInAs, fontSize = 14.sp, lineHeight = 20.sp, color = colors.text)
                    } else {
                        Column(Modifier.weight(1f)) {
                            Text(stringResource(R.string.sync_signed_in_as), fontSize = 14.sp, lineHeight = 20.sp, color = colors.muted)
                            Text(shownAs, fontSize = 14.sp, lineHeight = 20.sp, color = colors.text)
                        }
                    }
                }
                SyncStatusLine(report.status)
                if (report.loadingOlder) {
                    Note(AnnotatedString(stringResource(R.string.sync_loading_older)))
                }
                SignIns(sync, viewModel::connect)
                RetentionChoice(report.retention, viewModel::setRetention)
                Note(AnnotatedString(stringResource(R.string.sync_clears)))
                OutlineButton(
                    stringResource(R.string.sync_sign_out),
                    onClick = viewModel::signOut,
                    icon = Icons.AutoMirrored.Outlined.Logout,
                    enabled = !sync.signingOut && !sync.deleting,
                )
                Note(AnnotatedString(stringResource(R.string.sync_delete_hint)))
                ConfirmButton(
                    label = stringResource(if (sync.deleting) R.string.sync_deleting else R.string.sync_delete_account),
                    confirmLabel = stringResource(R.string.sync_delete_confirm),
                    confirming = confirming && !sync.deleting,
                    enabled = !sync.deleting && !sync.signingOut,
                    onClick = {
                        if (confirming) {
                            confirming = false
                            viewModel.deleteAccount()
                        } else {
                            confirming = true
                        }
                    },
                )
                if (sync.deleteFailed) {
                    ErrorNote(stringResource(R.string.sync_delete_failed))
                }
            } else {
                Note(AnnotatedString(stringResource(R.string.sync_explain)))
                ProviderButtons(viewModel::signIn, enabled = report.status != SyncStatus.Connecting && !sync.signingOut)
                when (sync.signInProblem) {
                    SignInProblem.Failed -> ErrorNote(stringResource(R.string.sync_sign_in_failed))
                    SignInProblem.EmailInUse -> ErrorNote(stringResource(R.string.sync_email_in_use))
                    null -> Unit
                }
                if (sync.deleteFailed) {
                    ErrorNote(stringResource(R.string.sync_delete_unfinished))
                }
                if (sync.appleStillListed) {
                    ErrorNote(stringResource(R.string.sync_apple_still_listed))
                }
            }
            Policies(viewModel::showInfo)
        }
    }
}

/** Google's and Apple's buttons for signing in, side by side where they fit. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ProviderButtons(onSignIn: (AccountProvider) -> Unit, enabled: Boolean = true) {
    // no space between rows: each button's touch area is 12dp taller than it looks
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for (provider in AccountProvider.entries) {
            ProviderButton(provider, onClick = { onSignIn(provider) }, enabled = enabled)
        }
    }
}

/**
 * Signs in with [provider], in its own colors and with its own logo: Apple's
 * button is black on light and white on dark. Both are one size, which grows
 * with the system's text size, in a touch area at least 48dp tall.
 */
@Composable
private fun ProviderButton(provider: AccountProvider, onClick: () -> Unit, enabled: Boolean) {
    val colors = ReaderTheme.colors
    val dark = isSystemInDarkTheme()
    val google = provider == AccountProvider.Google
    val fill = if (google) {
        colors.page
    } else if (dark) {
        Color.White
    } else {
        Color.Black
    }
    val content = if (google) {
        colors.text
    } else if (dark) {
        Color.Black
    } else {
        Color.White
    }
    val density = LocalDensity.current
    val scale = with(density) { PROVIDER_TITLE.value.sp.toDp() / PROVIDER_TITLE }.coerceIn(1f, MAX_PROVIDER_SCALE)
    Button(
        onClick = onClick,
        modifier = Modifier
            .minimumInteractiveComponentSize()
            .size(PROVIDER_WIDTH * scale, PROVIDER_HEIGHT * scale)
            .alpha(if (enabled) 1f else DISABLED_ALPHA),
        enabled = enabled,
        shape = RoundedCornerShape(8.dp),
        border = if (google) BorderStroke(1.dp, colors.line) else null,
        colors = ButtonDefaults.buttonColors(containerColor = fill, contentColor = content, disabledContainerColor = fill, disabledContentColor = content),
        contentPadding = PaddingValues(start = 4.dp, end = 8.dp),
    ) {
        Icon(
            painterResource(if (google) R.drawable.google_logo else R.drawable.apple_logo),
            null,
            modifier = Modifier.size(PROVIDER_LOGO_WIDTH * scale, PROVIDER_HEIGHT * scale),
            tint = if (google) Color.Unspecified else content,
        )
        Text(
            stringResource(if (google) R.string.sync_continue_google else R.string.sync_continue_apple),
            fontSize = with(density) { (PROVIDER_TITLE * scale).toSp() },
            fontWeight = FontWeight.Medium,
            maxLines = 1,
            softWrap = false,
        )
    }
}

/** Which sign-ins open the account, each on a row with a button to connect it when missing. */
@Composable
private fun SignIns(sync: SyncUi, onConnect: (AccountProvider) -> Unit) {
    val colors = ReaderTheme.colors
    Column(Modifier.padding(top = 12.dp)) {
        Text(stringResource(R.string.sync_sign_ins), fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium)
        Note(AnnotatedString(stringResource(R.string.sync_either_opens)), Modifier.padding(top = 4.dp, bottom = 8.dp))
        for (provider in AccountProvider.entries) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = PROVIDER_HEIGHT),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    stringResource(if (provider == AccountProvider.Google) R.string.sync_google else R.string.sync_apple),
                    fontSize = 14.sp,
                    lineHeight = 20.sp,
                    color = colors.text,
                )
                if (provider in sync.report.providers) {
                    Text(stringResource(R.string.sync_connected), fontSize = 14.sp, lineHeight = 20.sp, color = colors.muted)
                } else {
                    ProviderButton(provider, onClick = { onConnect(provider) }, enabled = !sync.connecting && !sync.deleting && !sync.signingOut)
                }
            }
        }
        when (sync.connectProblem) {
            ConnectProblem.Failed -> ErrorNote(stringResource(R.string.sync_connect_failed))
            ConnectProblem.InUse -> {
                // the sign-in that is missing is the one that could not be connected
                val google = AccountProvider.Google !in sync.report.providers
                InUseNote(stringResource(if (google) R.string.sync_google_in_use else R.string.sync_apple_in_use))
            }
            ConnectProblem.EmailInUse -> InUseNote(stringResource(R.string.sync_email_taken))
            null -> Unit
        }
    }
}

/** How sync is doing, in an icon and words. */
@Composable
private fun SyncStatusLine(status: SyncStatus) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        SyncStatusIcon(status, syncStatusColor(status), 16.dp)
        Text(syncStatusText(status), fontSize = 14.sp, lineHeight = 20.sp, color = ReaderTheme.colors.text)
    }
}

/** Something the person has to choose, announced when it appears, over its [answers]. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Question(text: String, answers: @Composable () -> Unit) {
    Text(
        text,
        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
        fontSize = 14.sp,
        lineHeight = 20.sp,
        color = ReaderTheme.colors.text,
    )
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) { answers() }
}

/** Says with [problem] that a sign-in belongs to another account, and links to the page that deletes that one without touching this device. */
@Composable
private fun InUseNote(problem: String) {
    val page = stringResource(R.string.delete_page_link)
    val steps = stringResource(R.string.sync_in_use_steps)
    ErrorNote(
        buildAnnotatedString {
            append("$problem ")
            withLink(LinkAnnotation.Url("$SITE_URL/delete", TextLinkStyles(SpanStyle(textDecoration = TextDecoration.Underline)))) { append(page) }
            append(" $steps")
        },
    )
}

@Composable
private fun ErrorNote(text: String) = ErrorNote(AnnotatedString(text))

/** Why the last account action did not work, in the error color and announced when it appears. */
@Composable
private fun ErrorNote(text: AnnotatedString) {
    Text(
        text,
        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
        fontSize = 14.sp,
        lineHeight = 20.sp,
        color = MaterialTheme.colorScheme.error,
    )
}

/** How long the account keeps synced articles, chosen from the offered lengths. */
@Composable
private fun RetentionChoice(retention: RetentionDays, onChange: (RetentionDays) -> Unit) {
    val labels = mapOf(
        30 to stringResource(R.string.retention_30),
        90 to stringResource(R.string.retention_90),
        365 to stringResource(R.string.retention_365),
        null to stringResource(R.string.retention_forever),
    )
    Column(Modifier.padding(top = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(stringResource(R.string.retention_label), fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium)
        Segmented(RETENTION_CHOICES.map { choice -> choice to labels.getValue(choice) }, retention, onChange, Modifier.fillMaxWidth())
        Note(AnnotatedString(stringResource(R.string.retention_note)))
    }
}

@Composable
private fun Note(text: AnnotatedString, modifier: Modifier = Modifier) {
    Text(text, modifier, fontSize = 14.sp, lineHeight = 20.sp, color = ReaderTheme.colors.muted)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Policies(onPage: (Detail) -> Unit) {
    val links = LocalUriHandler.current
    val colors = ReaderTheme.colors
    FlowRow(Modifier.fillMaxWidth().padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        val pages = listOf(
            R.string.privacy to { onPage(Detail.Privacy) },
            R.string.terms to { onPage(Detail.Terms) },
            R.string.contact to { onPage(Detail.Contact) },
            R.string.feedback to { links.openUri(SyncConfig.FEEDBACK_URL) },
            R.string.source to { links.openUri(SyncConfig.SOURCE_URL) },
        )
        for ((label, open) in pages) {
            TextButton(onClick = open, colors = ButtonDefaults.textButtonColors(contentColor = colors.muted)) {
                Text(stringResource(label), textDecoration = TextDecoration.Underline)
            }
        }
    }
}

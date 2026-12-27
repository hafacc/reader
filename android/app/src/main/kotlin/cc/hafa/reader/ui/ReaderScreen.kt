package cc.hafa.reader.ui

import android.content.ActivityNotFoundException
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterExitState
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalResources
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.UriHandler
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import cc.hafa.reader.R
import cc.hafa.reader.core.GatePhase
import cc.hafa.reader.core.viewKey
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.text.NumberFormat

// How long the loading screen takes to fade off the list, as on the web.
private const val COVER_FADE_MS = 150

// How long after the app's first frame Android's splash screen is taken to be gone: longer than handing over or fading it takes.
private const val SPLASH_ENDS_MS = 300L

/**
 * The phone layout: the article list, with the feed list in a drawer opened
 * from its bottom bar, and the article, view settings, add-feed, account, contact or policy screen over it.
 * System Back closes the drawer, then leaves the detail screen for the list,
 * then leaves the app.
 */
@Composable
fun ReaderScreen(viewModel: ReaderViewModel) {
    val snapshot by viewModel.snapshot.collectAsStateWithLifecycle()
    val gate by viewModel.gate.collectAsStateWithLifecycle()
    val colors = ReaderTheme.colors
    // Android says when its splash screen is gone only from 12 on, and only when it showed one.
    LaunchedEffect(viewModel) {
        withFrameNanos {}
        delay(SPLASH_ENDS_MS)
        viewModel.splashEnded()
    }
    val drawerState = rememberDrawerState(DrawerValue.Closed)
    val scope = rememberCoroutineScope()
    val listState = rememberLazyListState()
    val current = snapshot
    val platformLinks = LocalUriHandler.current
    val safeLinks = remember(platformLinks, viewModel) {
        SafeUriHandler(platformLinks) { viewModel.notify(Notice.Text(R.string.open_failed)) }
    }
    val snackbarHostState = remember { SnackbarHostState() }
    val resources = LocalResources.current
    val context = LocalContext.current
    LaunchedEffect(viewModel, resources, context) {
        viewModel.notices.collect { notice ->
            val message = when (notice) {
                is Notice.Text -> resources.getString(notice.text)
                is Notice.Count -> resources.getQuantityString(notice.text, notice.count, NumberFormat.getInstance().format(notice.count))
                is Notice.DelayedChecks -> resources.getString(R.string.checks_delayed)
                is Notice.Problem -> problemText(resources, notice.problem)
            }
            if (notice == Notice.DelayedChecks) {
                val action = resources.getString(R.string.open_settings)
                val result = snackbarHostState.showSnackbar(message, action, withDismissAction = true, duration = SnackbarDuration.Long)
                if (result == SnackbarResult.ActionPerformed && !openBatterySetting(context)) {
                    snackbarHostState.showSnackbar(resources.getString(R.string.settings_open_failed), withDismissAction = true)
                }
            } else {
                snackbarHostState.showSnackbar(message, withDismissAction = true)
            }
        }
    }
    val delayPending by viewModel.model.delayPending.collectAsStateWithLifecycle()
    LifecycleResumeEffect(viewModel, context, delayPending) {
        if (delayPending && viewModel.model.takeDelayPrompt(restricted = isBatteryOptimized(context))) {
            viewModel.notify(Notice.DelayedChecks)
        }
        onPauseOrDispose {}
    }
    CompositionLocalProvider(LocalUriHandler provides safeLinks, LocalSnackbarHostState provides snackbarHostState) {
        Box(
            Modifier
                .fillMaxSize()
                .background(colors.page),
        ) {
            if (current != null && current.state.loaded) {
                val state = current.state
                // The list starts again from its top for another view, and when a refresh ends.
                val listKey = "${viewKey(state.selection)}|${state.unreadOnly}|${current.view.viewSettings.sort}|${state.refreshesEnded}"
                LaunchedEffect(listKey) { listState.scrollToItem(0) }
                // On the list Back is left to the system, which leaves the app; the open drawer's sheet closes it on Back.
                BackHandler(enabled = drawerState.isClosed && viewModel.screen == Screen.Detail) { viewModel.back() }
                ModalNavigationDrawer(
                    drawerState = drawerState,
                    // Swiping right on the list marks an article read, so the drawer opens from its menu button and only swipes closed.
                    gesturesEnabled = drawerState.isOpen,
                    drawerContent = {
                        ModalDrawerSheet(
                            drawerState = drawerState,
                            drawerContainerColor = colors.side,
                            drawerContentColor = colors.text,
                        ) {
                            Sidebar(current, viewModel) { scope.launch { drawerState.close() } }
                        }
                    },
                ) {
                    ScreenContent(current, viewModel, listState) { scope.launch { drawerState.open() } }
                }
            }
            val covered = viewModel.covered(gate, current)
            AnimatedVisibility(visible = covered, enter = EnterTransition.None, exit = fadeOut(tween(COVER_FADE_MS))) {
                LoadingCover(
                    fromSplash = viewModel.splashShowing,
                    // Under the splash screen the logo keeps still, as it is there.
                    turning = gate.phase == GatePhase.Shown && !viewModel.splashShowing,
                    Modifier.blockingTouches(covered),
                )
            }
            if (covered) {
                // Back still leaves the app from the list, but does not move between screens behind the cover.
                BackHandler(enabled = drawerState.isOpen || viewModel.screen == Screen.Detail) {}
            }
        }
    }
}

/**
 * The loading screen: an opaque cover, so nothing half loaded shows. One that
 * starts [fromSplash] takes over from Android's splash screen with the same
 * still logo; any other starts blank. The logo's arcs move once [turning] and
 * go on while the cover fades.
 */
@Composable
private fun LoadingCover(fromSplash: Boolean, turning: Boolean, modifier: Modifier) {
    val still = remember { fromSplash }
    var turned by remember { mutableStateOf(false) }
    if (turning) {
        turned = true
    }
    Box(modifier.fillMaxSize().background(ReaderTheme.colors.page), contentAlignment = Alignment.Center) {
        if (still || turned) {
            SplashLogo(loading = turned)
        }
    }
}

/**
 * The list, or the detail screen on show, moving between them as
 * [placeTransform] describes. An article keeps showing as it slides off,
 * and the list comes back with that article in view.
 */
@Composable
private fun ScreenContent(snapshot: Snapshot, viewModel: ReaderViewModel, listState: LazyListState, onMenu: () -> Unit) {
    val place = PhonePlace(viewModel.screen, viewModel.detail.takeIf { viewModel.screen == Screen.Detail })
    val leaving = remember { LeavingArticle() }
    SideEffect {
        if (place.detail == Detail.Article && snapshot.view.current != null) {
            leaving.snapshot = snapshot
            leaving.towards = Offset.Zero
        } else if (place.detail != null && place.detail != Detail.Article) {
            leaving.snapshot = null
        }
    }
    val animate = animationsOn()
    val layoutDirection = LocalLayoutDirection.current
    AnimatedContent(
        targetState = place,
        transitionSpec = { placeTransform(animate, leaving, layoutDirection) },
        label = "screen",
    ) { shown ->
        val exiting = transition.targetState == EnterExitState.PostExit
        Box(Modifier.fillMaxSize().blockingTouches(exiting)) {
            if (shown.detail == null) {
                if (snapshot.state.feeds.isEmpty()) {
                    FirstFeedScreen(snapshot, viewModel, onMenu)
                } else {
                    EntryList(snapshot, viewModel, listState, onMenu, reveal = leaving.snapshot?.view?.current?.id ?: "")
                }
            } else {
                when (shown.detail) {
                    Detail.Article -> ArticleScreen(
                        if (exiting) leaving.snapshot ?: snapshot else snapshot,
                        viewModel,
                        leaving = exiting,
                        onClose = { towards ->
                            leaving.towards = towards
                            viewModel.back()
                        },
                    )
                    Detail.Settings -> SettingsScreen(snapshot, viewModel)
                    Detail.Add -> AddFeedScreen(snapshot, viewModel)
                    Detail.Account -> AccountScreen(viewModel)
                    Detail.Contact -> ContactScreen(viewModel)
                    Detail.Privacy -> PolicyScreen(Detail.Privacy, viewModel)
                    Detail.Terms -> PolicyScreen(Detail.Terms, viewModel)
                }
            }
        }
    }
}

/** Opens links, calling [onFail] when no installed app can open one (such as a mail link with no mail app). */
private class SafeUriHandler(private val platform: UriHandler, private val onFail: () -> Unit) : UriHandler {
    override fun openUri(uri: String) {
        try {
            platform.openUri(uri)
        } catch (_: IllegalArgumentException) {
            onFail()
        } catch (_: ActivityNotFoundException) {
            onFail()
        }
    }
}

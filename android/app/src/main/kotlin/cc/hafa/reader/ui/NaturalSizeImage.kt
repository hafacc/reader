package cc.hafa.reader.ui

import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import cc.hafa.reader.core.PictureChoice
import coil3.PlatformContext
import coil3.SingletonImageLoader
import coil3.compose.AsyncImage
import coil3.compose.LocalPlatformContext
import coil3.memory.MemoryCache
import coil3.request.CachePolicy
import coil3.request.Disposable
import coil3.request.ImageRequest
import coil3.size.Dimension
import coil3.size.Precision

/** Whether pictures come only from what this device already holds, as on an article drawn ahead while saving data. */
val LocalStoredPicturesOnly = compositionLocalOf { false }

/**
 * A request for the article picture at [address]. A copy already in memory
 * shows on the first frame, while the request is still being laid out; it is
 * kept apart from the list's thumbnails, which are too small to stand in.
 */
fun articlePicture(context: PlatformContext, address: String): ImageRequest.Builder {
    val key = articlePictureKey(address)
    return ImageRequest.Builder(context)
        .data(address)
        .memoryCacheKey(key)
        .placeholderMemoryCacheKey(key)
}

private fun articlePictureKey(address: String) = "article:$address"

/** Pictures being fetched ahead, each once: asking again keeps the ones still wanted going. */
class AheadPictures(private val context: PlatformContext) {
    private val fetching = mutableMapOf<String, Disposable>()

    /** Fetch the pictures at [addresses] ahead, as wide as an article shows them ([width] pixels), and stop any others. */
    fun want(addresses: Set<String>, width: Int) {
        (fetching.keys - addresses).forEach { address -> fetching.remove(address)?.dispose() }
        for (address in addresses - fetching.keys) {
            val request = articlePicture(context, address)
                .size(Dimension.Pixels(width), Dimension.Undefined)
                .precision(Precision.INEXACT)
                .build()
            fetching[address] = SingletonImageLoader.get(context).enqueue(request)
        }
    }

    /** Stop every fetch. */
    fun clear() {
        want(emptySet(), 0)
    }
}

/**
 * A picture from the web shown no wider than a browser would show it, so a
 * small picture is not stretched to fill [modifier]'s width: [declaredWidth]
 * dp when the image declares a width (0 when not), else its pixel width over
 * [density], as a browser counts CSS pixels.
 */
@Composable
fun NaturalSizeImage(
    model: String,
    contentDescription: String?,
    contentScale: ContentScale,
    modifier: Modifier = Modifier,
    declaredWidth: Double = 0.0,
    density: Double = 1.0,
) {
    val picture = PictureChoice(model, declaredWidth, density)
    val storedOnly = LocalStoredPicturesOnly.current
    val context = LocalPlatformContext.current
    var maxWidth by remember(picture) {
        // One already in memory starts at the width it is about to be measured at.
        val known = SingletonImageLoader.get(context).memoryCache?.get(MemoryCache.Key(articlePictureKey(model)))?.image?.width ?: 0
        mutableStateOf(if (declaredWidth > 0 || known > 0) picture.displayWidth(known.toDouble()).dp else Dp.Unspecified)
    }
    val request = remember(model, storedOnly, context) {
        articlePicture(context, model)
            .networkCachePolicy(if (storedOnly) CachePolicy.DISABLED else CachePolicy.ENABLED)
            .build()
    }
    AsyncImage(
        model = request,
        contentDescription = contentDescription,
        contentScale = contentScale,
        onSuccess = { state ->
            val width = state.painter.intrinsicSize.width
            // Coil decodes no smaller than the space it is given, so a picture
            // narrower than the screen reads here at its own pixel width.
            if (width.isFinite() && width > 0) {
                maxWidth = picture.displayWidth(width.toDouble()).dp
            }
        },
        modifier = Modifier.widthIn(max = maxWidth).then(modifier),
    )
}

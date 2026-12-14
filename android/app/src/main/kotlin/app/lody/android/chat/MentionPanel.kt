package app.lody.android.chat

import app.lody.android.designsystem.LodyIconButton as IconButton

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.lody.android.R
import app.lody.android.designsystem.*
import app.lody.android.runtime.MentionCandidate
import app.lody.android.runtime.MentionCatalogPage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

/** Closed set of mention categories shown in the panel (prompt shortcuts split out of `cmd`). */
enum class MentionCategory(val wire: String, val catalogKey: String = wire) {
    FILE("file"),
    SKILL("skill"),
    SESSION("session"),
    ROLE("role"),
    ISSUE("issue"),
    PR("pr"),
    SHORTCUT("shortcut", catalogKey = "cmd"),
    CMD("cmd");

    companion object {
        val runtimeCategories: List<String> = entries.map { it.catalogKey }.distinct()
        fun fromWire(wire: String): MentionCategory? = entries.firstOrNull { it.wire == wire }
        fun of(item: MentionCandidate): MentionCategory? = fromWire(item.category)
    }
}

/**
 * Active trigger scope. Separates whole-prompt `/` & `、` (shortcuts + agent commands)
 * from `@cmd:` (agent commands only) and inline `/` & `、` (prompt shortcuts only) by type.
 */
sealed interface MentionScope {
    data object All : MentionScope
    data object SlashWholePrompt : MentionScope
    data class Category(val category: MentionCategory) : MentionScope

    fun includes(category: MentionCategory?): Boolean = when (this) {
        All -> category != null
        SlashWholePrompt -> category == MentionCategory.SHORTCUT || category == MentionCategory.CMD
        is Category -> category == this.category
    }
}

/** One level of the mention panel: the categories (or typed matches), one category, or a folder. */
sealed interface MentionLevel {
    data object Root : MentionLevel
    data class Category(val category: MentionCategory) : MentionLevel
    data class Directory(val path: String) : MentionLevel
}

/**
 * The composer's @ references, after iOS `ChatMentionPanel` (Notion-style): typing a trigger
 * (`@`, `$`/`￥`/`¥` for skills, `/` or `、` for commands at the start / shortcuts inline) opens
 * a panel docked on the keyboard under the prompt; the text after the trigger filters the level.
 */
object Mentions {
    const val MAX_PROMPT_LENGTH = 32_000
    const val DEFAULT_ROLE_EMOJI = "🪼"

    /** What the runtime lists (`mentionCatalog` categories). */
    val categories: List<String> = MentionCategory.runtimeCategories

    /** The trigger the caret is in: UTF-16 span, query after the trigger, and typed scope. */
    data class Trigger(val start: Int, val end: Int, val query: String, val scope: MentionScope)

    private val token = Regex("(?:^|\\s)(?:([@$￥¥][^\\s@$￥¥]*)|([/、][^\\s/、]*))$")

    /**
     * Resolves the active trigger at a collapsed UTF-16 caret:
     * - `@` (and `@<ns>:`), `$`/`￥`/`¥`, and `/`/`、` require text start or preceding whitespace.
     * - `/` or `、` owning the whole prompt (`start == 0 && end == length`) scopes to [MentionScope.SlashWholePrompt];
     *   with any surrounding text it scopes strictly to [MentionCategory.SHORTCUT].
     * - For `/`, any `/` in the contiguous non-whitespace suffix suppresses triggering (`/tmp/file`).
     */
    fun trigger(value: TextFieldValue): Trigger? {
        val selection = value.selection
        // Keyboards compose Latin words too (Gboard), so a composing query still filters.
        if (!selection.collapsed) return null
        val caret = selection.start
        if (caret <= 0 || caret > value.text.length) return null
        val match = token.find(value.text.substring(0, caret)) ?: return null
        val group = match.groups[1] ?: match.groups[2] ?: return null
        val triggerChar = group.value.first()
        if (triggerChar == '/') {
            val tail = value.text.substring(caret).takeWhile { !it.isWhitespace() }
            if ('/' in tail) return null
        }
        var query = group.value.drop(1)
        val scope: MentionScope = when (triggerChar) {
            '$', '￥', '¥' -> MentionScope.Category(MentionCategory.SKILL)
            '/', '、' -> {
                val wholePrompt = group.range.first == 0 && caret == value.text.length
                if (wholePrompt) MentionScope.SlashWholePrompt else MentionScope.Category(MentionCategory.SHORTCUT)
            }
            else -> {
                val colon = query.indexOf(':')
                val category = if (colon > 0) MentionCategory.fromWire(query.substring(0, colon)) else null
                if (category != null) {
                    query = query.substring(colon + 1)
                    MentionScope.Category(category)
                } else {
                    MentionScope.All
                }
            }
        }
        return Trigger(group.range.first, caret, query, scope)
    }

    private fun parent(path: String) = path.substringBeforeLast('/', "")

    private fun matches(item: MentionCandidate, query: String) =
        query.isEmpty() || "${item.name} ${item.path} ${item.subtitle}".contains(query, ignoreCase = true)

    /** The rows one level shows; root categories are `kind = "category"` with `path` = category wire id. */
    fun rows(level: MentionLevel, catalogs: Map<String, MentionCatalogPage>, trigger: Trigger): List<MentionCandidate> {
        val items = categories.flatMap { catalogs[it]?.items.orEmpty() }
        val query = trigger.query
        return when (level) {
            MentionLevel.Root ->
                if (query.isEmpty() && trigger.scope == MentionScope.All) {
                    MentionCategory.entries.filter { category ->
                        category == MentionCategory.FILE || category == MentionCategory.SKILL || category == MentionCategory.SESSION ||
                            items.any { MentionCategory.of(it) == category }
                    }.map { MentionCandidate(it.wire, it.wire, "category") }
                } else items.filter { trigger.scope.includes(MentionCategory.of(it)) && matches(it, query) }.let { found ->
                    // Whole-prompt `/` leads with prompt shortcuts, then the agent's commands (web's category order).
                    if (trigger.scope == MentionScope.SlashWholePrompt) {
                        found.filter { MentionCategory.of(it) == MentionCategory.SHORTCUT } +
                            found.filter { MentionCategory.of(it) != MentionCategory.SHORTCUT }
                    } else found
                }
            is MentionLevel.Category -> {
                val scoped = items.filter { MentionCategory.of(it) == level.category }
                if (level.category == MentionCategory.FILE && query.isEmpty()) scoped.filter { parent(it.path).isEmpty() }
                else scoped.filter { matches(it, query) }
            }
            is MentionLevel.Directory -> {
                val files = items.filter { MentionCategory.of(it) == MentionCategory.FILE }
                if (query.isEmpty()) files.filter { parent(it.path) == level.path }
                else files.filter { it.path.startsWith(level.path + "/") && matches(it, query) }
            }
        }.distinctBy { it.path to it.kind }
    }

    /** Replaces [trigger] with [item]'s token and a single separating space; returns null if over [maxLength]. */
    fun insert(
        value: TextFieldValue,
        trigger: Trigger,
        item: MentionCandidate,
        maxLength: Int = MAX_PROMPT_LENGTH,
    ): TextFieldValue? = insertText(value, trigger, token(item), maxLength)

    /**
     * Replaces [trigger] with [text] and a single separating space, absorbing one immediately
     * following space so mid-text insertion never doubles spaces. Returns null if out of bounds
     * or if the result would exceed [maxLength] UTF-16 code units.
     */
    fun insertText(
        value: TextFieldValue,
        trigger: Trigger,
        text: String,
        maxLength: Int = MAX_PROMPT_LENGTH,
    ): TextFieldValue? {
        if (trigger.start < 0 || trigger.end < trigger.start || trigger.end > value.text.length) return null
        val endsWithSpace = text.endsWith(' ')
        val nextIsSpace = trigger.end < value.text.length && value.text[trigger.end] == ' '
        val replaceEnd = if (nextIsSpace) trigger.end + 1 else trigger.end
        val written = if (endsWithSpace) text else "$text "
        val resultLength = value.text.length - (replaceEnd - trigger.start) + written.length
        if (resultLength > maxLength) return null
        val next = value.text.replaceRange(trigger.start, replaceEnd, written)
        return TextFieldValue(next, TextRange(trigger.start + written.length))
    }

    /** What the prompt shows for a reference: an Agent Role reads as its emoji and name (web). */
    fun shown(item: MentionCandidate): String =
        if (item.kind == "role") roleLabel(item.emoji, item.name) else if (item.kind == "session") "@${item.name}" else item.insertText ?: "@${item.path}"

    fun token(item: MentionCandidate): String = item.insertText ?: "@${item.path}"

    fun roleLabel(emoji: String?, name: String) = listOf(emoji?.takeIf { it.isNotEmpty() } ?: DEFAULT_ROLE_EMOJI, name).joinToString(" ")

    /**
     * A prompt shortcut's body as wire prompt text (web `prepareShortcutSelection`): each reference
     * becomes its token — files `@path`, skills `$name`, issues/PRs `#number`, Agent Roles `@role:<id>`
     * (rendered visually as emoji + name by [MentionPresentation]).
     */
    fun shortcutText(body: org.json.JSONObject, catalogs: Map<String, MentionCatalogPage>): String {
        val prompt = body.optString("prompt")
        val list = body.optJSONArray("mentions") ?: org.json.JSONArray()
        val mentions = (0 until list.length()).map { list.getJSONObject(it) }.sortedBy { it.optInt("start") }
        val roles = catalogs["role"]?.items.orEmpty()
        val out = StringBuilder()
        var cursor = 0
        for (mention in mentions) {
            val start = mention.optInt("start", -1)
            val end = mention.optInt("end", -1)
            if (start < cursor || end <= start || end > prompt.length) continue
            out.append(prompt, cursor, start)
            val label = prompt.substring(start, end)
            val target = mention.optJSONObject("target") ?: org.json.JSONObject()
            out.append(
                when (target.optString("kind")) {
                    "file" -> "@" + target.optString("path")
                    "skill" -> if (label.startsWith("$")) label else "$$label"
                    "issue", "pull_request" -> "#" + target.optInt("number")
                    "agent_role" -> {
                        val id = target.optString("agentRoleId")
                        val item = roles.firstOrNull { it.path == id || it.path.startsWith("$id@") }
                        item?.let { token(it) } ?: "@role:$id"
                    }
                    else -> label
                },
            )
            cursor = end
        }
        if (cursor < prompt.length) out.append(prompt, cursor, prompt.length)
        return out.toString()
    }

    fun label(category: MentionCategory): Int = when (category) {
        MentionCategory.FILE -> R.string.mention_files
        MentionCategory.SKILL -> R.string.mention_skills
        MentionCategory.SESSION -> R.string.mention_sessions
        MentionCategory.ROLE -> R.string.mention_roles
        MentionCategory.ISSUE -> R.string.mention_issues
        MentionCategory.PR -> R.string.mention_prs
        MentionCategory.SHORTCUT -> R.string.mention_shortcuts
        MentionCategory.CMD -> R.string.mention_commands
    }

    fun icon(category: MentionCategory): ImageVector = when (category) {
        MentionCategory.FILE -> LodyIcons.File
        MentionCategory.SKILL -> LodyIcons.Sparkles
        MentionCategory.SESSION -> LodyIcons.Sessions
        MentionCategory.ROLE -> LodyIcons.User
        MentionCategory.ISSUE -> LodyIcons.Alert
        MentionCategory.PR -> LodyIcons.PullRequest
        MentionCategory.SHORTCUT -> LodyIcons.Star
        MentionCategory.CMD -> LodyIcons.Terminal
    }

    fun icon(item: MentionCandidate): ImageVector {
        if (item.kind == "directory") return LodyIcons.Folder
        val category = if (item.kind == "category") MentionCategory.fromWire(item.path) else MentionCategory.of(item)
        return category?.let(::icon) ?: LodyIcons.File
    }
}

/**
 * The panel itself, docked between the prompt and the keyboard. It never takes focus, so the
 * keyboard stays up; categories and folders push the next level, sliding in from the end (back
 * slides it away), with a header carrying back and the level's title.
 */
@Composable
fun MentionPanel(
    stack: List<MentionLevel>,
    rowsFor: (MentionLevel) -> List<MentionCandidate>,
    loading: (MentionLevel) -> Boolean,
    onPush: (MentionLevel) -> Unit,
    onPop: () -> Unit,
    onInsert: (MentionCandidate) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = LodyTheme.colors
    val type = LodyTheme.typography
    val haptics = LocalHapticFeedback.current
    BackHandler(enabled = stack.size > 1, onBack = onPop)
    Column(
        modifier
            .fillMaxWidth()
            .height(MentionPanelHeight)
            .clip(RoundedCornerShape(topStart = LodyRadius.xl, topEnd = LodyRadius.xl))
            .background(colors.bgRaised),
    ) {
        HorizontalDivider(color = colors.borderSubtle, thickness = 0.5.dp)
        AnimatedContent(
            targetState = stack,
            transitionSpec = {
                val forward = targetState.size >= initialState.size
                val duration = 280
                if (forward) {
                    (slideInHorizontally(tween(duration)) { it } + fadeIn(tween(duration)))
                        .togetherWith(slideOutHorizontally(tween(duration)) { -it / 4 } + fadeOut(tween(duration)))
                } else {
                    (slideInHorizontally(tween(duration)) { -it / 4 } + fadeIn(tween(duration)))
                        .togetherWith(slideOutHorizontally(tween(duration)) { it } + fadeOut(tween(duration)))
                }.using(SizeTransform(clip = true))
            },
            contentKey = { it.size to it.lastOrNull() },
            label = "mention-level",
        ) { levels ->
            val level = levels.last()
            Column(Modifier.fillMaxSize()) {
                if (levels.size > 1) {
                    val back = stringResource(R.string.mention_back)
                    Row(Modifier.fillMaxWidth().heightIn(min = LodySize.controlLg), verticalAlignment = Alignment.CenterVertically) {
                        IconButton(onClick = onPop, modifier = Modifier.semantics { contentDescription = back }) {
                            Icon(LodyIcons.Back, contentDescription = null, tint = colors.iconPrimary, modifier = Modifier.size(LodyIconSize.md))
                        }
                        Text(
                            when (level) {
                                is MentionLevel.Category -> stringResource(Mentions.label(level.category))
                                is MentionLevel.Directory -> level.path.substringAfterLast('/')
                                MentionLevel.Root -> ""
                            },
                            style = type.headline, color = colors.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                    }
                    HorizontalDivider(color = colors.borderSubtle, thickness = 0.5.dp)
                }
                val rows = rowsFor(level)
                LazyColumn(Modifier.fillMaxSize()) {
                    if (level is MentionLevel.Directory) {
                        item(key = "use-directory") {
                            MentionRow(
                                icon = LodyIcons.Folder, title = stringResource(R.string.mention_directory, level.path.substringAfterLast('/')),
                                subtitle = "", accent = true, disclosure = false,
                            ) { haptics.performHapticFeedback(HapticFeedbackType.Confirm); onInsert(MentionCandidate(level.path, level.path.substringAfterLast('/'), "directory")) }
                        }
                    }
                    items(rows, key = { it.kind + "\n" + it.path }) { item ->
                        val browse = item.kind == "category" || item.kind == "directory"
                        val title = when (item.kind) {
                            "category" -> MentionCategory.fromWire(item.path)?.let { stringResource(Mentions.label(it)) } ?: item.name
                            "file", "directory" -> item.path.substringAfterLast('/')
                            "skill", "cmd" -> item.insertText ?: item.name
                            else -> item.name
                        }
                        val subtitle = when (item.kind) {
                            "file", "directory" -> item.path.substringBeforeLast('/', "")
                            else -> item.subtitle
                        }
                        MentionRow(
                            icon = Mentions.icon(item),
                            title = title, subtitle = subtitle, accent = false, disclosure = browse,
                            emoji = if (item.kind == "role") item.emoji?.takeIf { it.isNotEmpty() } ?: Mentions.DEFAULT_ROLE_EMOJI else null,
                        ) {
                            when (item.kind) {
                                "category" -> MentionCategory.fromWire(item.path)?.let {
                                    haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
                                    onPush(MentionLevel.Category(it))
                                }
                                "directory" -> { haptics.performHapticFeedback(HapticFeedbackType.SegmentTick); onPush(MentionLevel.Directory(item.path)) }
                                else -> { haptics.performHapticFeedback(HapticFeedbackType.Confirm); onInsert(item) }
                            }
                        }
                    }
                    if (rows.isEmpty() && level !is MentionLevel.Directory) {
                        item(key = "empty") {
                            Box(Modifier.fillMaxWidth().padding(vertical = LodySpacing.xl), contentAlignment = Alignment.Center) {
                                Text(
                                    stringResource(if (loading(level)) R.string.mention_loading else R.string.mention_empty),
                                    style = type.subhead, color = colors.textSecondary,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

/** The panel's height while shown; the keyboard sits right below it. */
val MentionPanelHeight = 280.dp

/** One composer's references: the catalogs read for it and the panel's level stack. */
@Stable
class MentionState {
    var catalogs by mutableStateOf(emptyMap<String, MentionCatalogPage>())
    var pending by mutableStateOf(Mentions.categories.toSet())
    private var stack by mutableStateOf(listOf<MentionLevel>(MentionLevel.Root))
    private var stackKey by mutableStateOf<Pair<Int, MentionScope>?>(null)

    /** Returns the active level stack synchronously, collapsing to Root whenever the trigger moves or changes scope. */
    fun effectiveStack(trigger: Mentions.Trigger?): List<MentionLevel> {
        if (trigger == null) return listOf(MentionLevel.Root)
        val key = trigger.start to trigger.scope
        return if (stackKey == key) stack else listOf(MentionLevel.Root)
    }

    fun push(level: MentionLevel, trigger: Mentions.Trigger?) {
        val key = trigger?.let { it.start to it.scope } ?: return
        stack = effectiveStack(trigger) + level
        stackKey = key
    }

    fun pop(trigger: Mentions.Trigger?) {
        val current = effectiveStack(trigger)
        if (current.size > 1) {
            stack = current.dropLast(1)
            stackKey = trigger?.let { it.start to it.scope }
        }
    }

    fun resetStack() {
        if (stack.size > 1 || stackKey != null) {
            stack = listOf(MentionLevel.Root)
            stackKey = null
        }
    }

    internal fun presentation(color: androidx.compose.ui.graphics.Color) = MentionPresentation(catalogs.values.flatMap { it.items }, color)

    /** Reads every category in parallel; a category that fails stays empty. */
    suspend fun load(fetch: suspend (String) -> MentionCatalogPage) = coroutineScope {
        pending = Mentions.categories.toSet()
        Mentions.categories.forEach { category ->
            launch {
                try {
                    val page = fetch(category)
                    catalogs = catalogs + (category to page)
                } catch (cancelled: CancellationException) { throw cancelled }
                catch (_: Exception) { /* The other categories still work. */ }
                finally { pending = pending - category }
            }
        }
    }
}

@Composable
fun rememberMentionState(vararg keys: Any?): MentionState = remember(*keys) { MentionState() }

/**
 * The panel as a composer host places it: right below the composer, at the bottom of a column
 * that already sits on the keyboard (`imePadding`). Shown while [active] (the prompt focused and
 * able to send) and the caret is in a trigger; choosing a row writes the reference into the field.
 */
@Composable
fun MentionDock(
    state: MentionState,
    field: TextFieldValue,
    active: Boolean,
    /** Reads a prompt shortcut's body by id; without it the `/shortcut:<slug>` token goes in. */
    loadShortcut: (suspend (String) -> org.json.JSONObject)? = null,
    onFieldChange: (TextFieldValue) -> Unit,
) {
    val loads = rememberCoroutineScope()
    val latest by rememberUpdatedState(field)
    val latestActive by rememberUpdatedState(active)
    var shortcutJob by remember { mutableStateOf<Job?>(null) }
    val trigger = if (active) Mentions.trigger(field) else null
    val stack = state.effectiveStack(trigger)
    val triggerKey = trigger?.let { it.start to it.scope }

    // Keep stored stack clean and cancel any in-flight shortcut read when trigger or focus leaves.
    SideEffect { if (stack.size <= 1) state.resetStack() }
    LaunchedEffect(active, triggerKey) {
        shortcutJob?.cancel()
        shortcutJob = null
    }
    DisposableEffect(Unit) {
        onDispose { shortcutJob?.cancel() }
    }

    fun commit(before: TextFieldValue, current: Mentions.Trigger, text: String) {
        Mentions.insertText(before, current, text)?.let(onFieldChange)
        state.resetStack()
    }

    val show = trigger != null &&
        (stack.size > 1 || Mentions.rows(MentionLevel.Root, state.catalogs, trigger).isNotEmpty())
    AnimatedVisibility(
        show,
        enter = expandVertically(expandFrom = Alignment.Top) + fadeIn(),
        exit = shrinkVertically(shrinkTowards = Alignment.Top) + fadeOut(),
    ) {
        MentionPanel(
            stack = stack,
            rowsFor = { level -> if (trigger == null) emptyList() else Mentions.rows(level, state.catalogs, trigger) },
            loading = { level ->
                when (level) {
                    is MentionLevel.Category -> level.category.catalogKey in state.pending
                    is MentionLevel.Directory -> MentionCategory.FILE.catalogKey in state.pending
                    MentionLevel.Root -> state.pending.isNotEmpty()
                }
            },
            onPush = { state.push(it, trigger) },
            onPop = { state.pop(trigger) },
            onInsert = { item ->
                val current = trigger ?: return@MentionPanel
                shortcutJob?.cancel()
                shortcutJob = null
                if (MentionCategory.of(item) == MentionCategory.SHORTCUT && loadShortcut != null) {
                    val before = field
                    shortcutJob = loads.launch {
                        val body = try { loadShortcut(item.path) } catch (cancelled: CancellationException) { throw cancelled } catch (_: Exception) { null }
                        if (!latestActive || latest.text != before.text || latest.selection != before.selection) return@launch
                        val text = body?.let { Mentions.shortcutText(it, state.catalogs) } ?: Mentions.token(item)
                        commit(before, current, text)
                    }
                } else {
                    commit(field, current, Mentions.token(item))
                }
            },
        )
    }
}

@Composable
private fun MentionRow(
    icon: ImageVector, title: String, subtitle: String, accent: Boolean, disclosure: Boolean,
    emoji: String? = null, onClick: () -> Unit,
) {
    val colors = LodyTheme.colors
    val type = LodyTheme.typography
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = LodySize.listRow)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = LodyLayout.screenPaddingX, vertical = LodySpacing.sm),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(LodySpacing.md),
    ) {
        if (emoji != null) {
            Box(Modifier.size(LodyIconSize.md), contentAlignment = Alignment.Center) {
                Text(emoji, fontSize = with(LocalDensity.current) { (LodyIconSize.md * 0.85f).toSp() })
            }
        } else {
            Icon(icon, contentDescription = null, tint = if (accent) colors.accentFg else colors.iconSecondary, modifier = Modifier.size(LodyIconSize.md))
        }
        Column(Modifier.weight(1f)) {
            Text(title, style = type.body, color = if (accent) colors.accentFg else colors.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (subtitle.isNotEmpty()) {
                Text(subtitle, style = type.footnote, color = colors.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (disclosure) Icon(LodyIcons.Forward, contentDescription = null, tint = colors.iconTertiary, modifier = Modifier.size(LodyIconSize.sm))
    }
}

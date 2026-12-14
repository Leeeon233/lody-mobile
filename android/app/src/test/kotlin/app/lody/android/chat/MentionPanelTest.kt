package app.lody.android.chat

import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import app.lody.android.runtime.MentionCandidate
import app.lody.android.runtime.MentionCatalogPage
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class MentionPanelTest {
    private val reviewShortcut = MentionCandidate("shortcut-review", "/shortcut:review", "cmd", "Review Diff", insertText = "/shortcut:review")
    private val askShortcut = MentionCandidate("shortcut-ask", "/shortcut:ask", "cmd", "Ask Helper", insertText = "/shortcut:ask")
    private val compactCommand = MentionCandidate("compact", "compact", "cmd", "Compact", insertText = "/compact")
    private val skillItem = MentionCandidate("/skills/auth/SKILL.md", "auth-review", "skill", "Auth", insertText = "\$auth-review")
    private val fileItem = MentionCandidate("src/app.ts", "app.ts", "file", "src", insertText = "@src/app.ts")
    private val roleItem = MentionCandidate("role-1", "Reviewer", "role", "Reviews", insertText = "@role:role-1", emoji = "🧪")

    private val catalogs = mapOf(
        "cmd" to MentionCatalogPage(listOf(compactCommand, reviewShortcut, askShortcut)),
        "skill" to MentionCatalogPage(listOf(skillItem)),
        "file" to MentionCatalogPage(listOf(fileItem)),
        "role" to MentionCatalogPage(listOf(roleItem)),
    )

    private fun field(text: String, caret: Int = text.length) = TextFieldValue(text, TextRange(caret))

    @Test
    fun triggerParsingAndTypedScopesMatchWeb() {
        val positive = listOf(
            Triple("/", 1, Mentions.Trigger(0, 1, "", MentionScope.SlashWholePrompt)),
            Triple("/compact", 8, Mentions.Trigger(0, 8, "compact", MentionScope.SlashWholePrompt)),
            Triple("、comp", 5, Mentions.Trigger(0, 5, "comp", MentionScope.SlashWholePrompt)),
            Triple("hello /", 7, Mentions.Trigger(6, 7, "", MentionScope.Category(MentionCategory.SHORTCUT))),
            Triple("hello /rev world", 10, Mentions.Trigger(6, 10, "rev", MentionScope.Category(MentionCategory.SHORTCUT))),
            Triple("hello /revworld", 10, Mentions.Trigger(6, 10, "rev", MentionScope.Category(MentionCategory.SHORTCUT))),
            Triple("/ world", 1, Mentions.Trigger(0, 1, "", MentionScope.Category(MentionCategory.SHORTCUT))),
            Triple("line1\n/rev", 10, Mentions.Trigger(6, 10, "rev", MentionScope.Category(MentionCategory.SHORTCUT))),
            Triple("😀 /rev", 7, Mentions.Trigger(3, 7, "rev", MentionScope.Category(MentionCategory.SHORTCUT))),
            Triple("请帮我 、rev 一下", 8, Mentions.Trigger(4, 8, "rev", MentionScope.Category(MentionCategory.SHORTCUT))),
            Triple("请用 ￥auth 检查", 8, Mentions.Trigger(3, 8, "auth", MentionScope.Category(MentionCategory.SKILL))),
            Triple("请用 ¥auth 检查", 8, Mentions.Trigger(3, 8, "auth", MentionScope.Category(MentionCategory.SKILL))),
            Triple("hello @shortcut:rev", 19, Mentions.Trigger(6, 19, "rev", MentionScope.Category(MentionCategory.SHORTCUT))),
            Triple("hello @cmd:comp", 15, Mentions.Trigger(6, 15, "comp", MentionScope.Category(MentionCategory.CMD))),
        )
        for ((text, caret, expected) in positive) {
            assertEquals("Mismatch for $text @ $caret", expected, Mentions.trigger(field(text, caret)))
        }

        val blocked = listOf(
            "https://example.com/foo" to 20, "https://example.com/foo" to 23,
            "src/app" to 7, "打开/关闭" to 5, "苹果、香蕉" to 3, "苹果、香蕉" to 5, "、a、b" to 4,
            "foo,/rev" to 8, "(/rev" to 5,
            "/tmp/file" to 1, "/tmp/file" to 4, "/tmp/file" to 9, "read /tmp/file" to 9,
            "价格￥100" to 6, "100¥" to 4, "/rev " to 5, "mail@host" to 9,
        )
        for ((text, caret) in blocked) {
            assertNull("Must not trigger on $text @ $caret", Mentions.trigger(field(text, caret)))
        }
        assertNull(Mentions.trigger(TextFieldValue("hello /rev", TextRange(6, 10))))
    }

    @Test
    fun rowsEnforceWholePromptVsInlineAndCommandNamespaceSeparation() {
        // Whole-prompt `/` and `、` list shortcuts before commands.
        for (trigger in listOf("/", "、")) {
            val parsed = Mentions.trigger(field(trigger))!!
            assertEquals(listOf("shortcut-review", "shortcut-ask", "compact"), Mentions.rows(MentionLevel.Root, catalogs, parsed).map { it.path })
        }
        // `@cmd:` lists ONLY agent commands (never leaks prompt shortcuts).
        assertEquals(listOf("compact"), Mentions.rows(MentionLevel.Root, catalogs, Mentions.trigger(field("@cmd:"))!!).map { it.path })
        // Inline `/` and `、` list ONLY prompt shortcuts (never commands).
        for ((text, caret) in listOf("hello /" to 7, "请帮我 、" to 5, "/ world" to 1, "、 world" to 1)) {
            assertEquals(listOf("shortcut-review", "shortcut-ask"), Mentions.rows(MentionLevel.Root, catalogs, Mentions.trigger(field(text, caret))!!).map { it.path })
        }
        for (text in listOf("hello /compact", "请帮我 、compact", "read /tmp")) {
            assertTrue(Mentions.rows(MentionLevel.Root, catalogs, Mentions.trigger(field(text))!!).isEmpty())
        }
        val commandsOnly = mapOf("cmd" to MentionCatalogPage(listOf(compactCommand)))
        assertTrue(Mentions.rows(MentionLevel.Root, commandsOnly, Mentions.trigger(field("hello /"))!!).isEmpty())
    }

    @Test
    fun replacementPreservesSurroundingTextAvoidsDoubleSpaceAndEnforcesLimit() {
        val cases = listOf(
            Triple(field("hello /rev world", 10), "Review the diff", field("hello Review the diff world", 22)),
            Triple(field("hello /revworld", 10), "Review the diff", field("hello Review the diff world", 22)),
            Triple(field("hello /rev"), "Review the diff", field("hello Review the diff ", 22)),
            Triple(field("/rev world", 4), "Review the diff", field("Review the diff world", 16)),
            Triple(field("第一行\n请帮我 😀 、rev 一下", 15), "Review the diff", field("第一行\n请帮我 😀 Review the diff 一下", 27)),
            Triple(field("hello /rev world", 10), "Review the diff ", field("hello Review the diff world", 22)),
            Triple(field("before /chk after", 11), "Inspect @src/app.ts", field("before Inspect @src/app.ts after", 27)),
        )
        for ((input, replacement, expected) in cases) {
            val result = Mentions.insertText(input, Mentions.trigger(input)!!, replacement)
            assertEquals(expected, result)
            assertNull(Mentions.trigger(result!!))
        }

        // Canonical token insertion for Chinese command and skill triggers.
        assertEquals(field("/compact ", 9), Mentions.insert(field("、comp"), Mentions.trigger(field("、comp"))!!, compactCommand))
        for (symbol in listOf("$", "￥", "¥")) {
            val input = field("请用 ${symbol}auth 检查", 8)
            assertEquals(field("请用 \$auth-review 检查", 16), Mentions.insert(input, Mentions.trigger(input)!!, skillItem))
        }

        // 32,000 UTF-16 char limit: exact fit succeeds, +1 returns null.
        val nearLimit = field("a".repeat(Mentions.MAX_PROMPT_LENGTH - 4) + " /r")
        val trigger = Mentions.trigger(nearLimit)!!
        assertEquals(Mentions.MAX_PROMPT_LENGTH, Mentions.insertText(nearLimit, trigger, "12")?.text?.length)
        assertNull(Mentions.insertText(nearLimit, trigger, "123"))
    }

    @Test
    fun shortcutTextExpandsAllReferenceKindsToWireTokens() {
        val body = JSONObject().put("prompt", "Ask @Reviewer on @src/app.ts with auth for #1 and #2").put(
            "mentions",
            JSONArray()
                .put(JSONObject().put("start", 4).put("end", 13).put("target", JSONObject().put("kind", "agent_role").put("agentRoleId", "role-1")))
                .put(JSONObject().put("start", 17).put("end", 28).put("target", JSONObject().put("kind", "file").put("path", "src/app.ts")))
                .put(JSONObject().put("start", 34).put("end", 38).put("target", JSONObject().put("kind", "skill")))
                .put(JSONObject().put("start", 43).put("end", 45).put("target", JSONObject().put("kind", "issue").put("number", 1)))
                .put(JSONObject().put("start", 50).put("end", 52).put("target", JSONObject().put("kind", "pull_request").put("number", 2))),
        )
        assertEquals("Ask @role:role-1 on @src/app.ts with \$auth for #1 and #2", Mentions.shortcutText(body, catalogs))
    }

    @Test
    fun mentionStateEffectiveStackResetsSynchronouslyOnScopeOrTriggerChange() {
        val state = MentionState()
        val atTrigger = Mentions.trigger(field("@"))!!
        state.push(MentionLevel.Category(MentionCategory.FILE), atTrigger)
        assertEquals(listOf(MentionLevel.Root, MentionLevel.Category(MentionCategory.FILE)), state.effectiveStack(atTrigger))

        // Typing after `@` at the same start keeps the pushed category.
        val atTyped = Mentions.trigger(field("@app"))!!
        assertEquals(2, state.effectiveStack(atTyped).size)

        // Switching to inline `/`, `@file:`, or losing trigger immediately collapses to Root without waiting for an effect.
        assertEquals(listOf(MentionLevel.Root), state.effectiveStack(Mentions.trigger(field("hello /rev"))))
        assertEquals(listOf(MentionLevel.Root), state.effectiveStack(Mentions.trigger(field("@file:"))))
        assertEquals(listOf(MentionLevel.Root), state.effectiveStack(null))
    }
}

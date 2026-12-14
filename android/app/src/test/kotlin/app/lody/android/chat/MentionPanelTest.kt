package app.lody.android.chat

import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import app.lody.android.runtime.MentionCandidate
import app.lody.android.runtime.MentionCatalogPage
import org.junit.Assert.*
import org.junit.Test

class MentionPanelTest {
    private val reviewShortcut = MentionCandidate(
        path = "shortcut-review",
        name = "/shortcut:review",
        kind = "cmd",
        subtitle = "Review Diff",
        insertText = "/shortcut:review",
    )
    private val askShortcut = MentionCandidate(
        path = "shortcut-ask",
        name = "/shortcut:ask",
        kind = "cmd",
        subtitle = "Ask Helper",
        insertText = "/shortcut:ask",
    )
    private val compactCommand = MentionCandidate(
        path = "compact",
        name = "compact",
        kind = "cmd",
        subtitle = "Compact conversation",
        insertText = "/compact",
    )
    private val skillItem = MentionCandidate(
        path = "/skills/auth/SKILL.md",
        name = "auth-review",
        kind = "skill",
        subtitle = "Review authentication",
        insertText = "\$auth-review",
    )
    private val fileItem = MentionCandidate(
        path = "src/app.ts",
        name = "app.ts",
        kind = "file",
        subtitle = "src",
        insertText = "@src/app.ts",
    )

    private val catalogs = mapOf(
        "cmd" to MentionCatalogPage(listOf(compactCommand, reviewShortcut, askShortcut)),
        "skill" to MentionCatalogPage(listOf(skillItem)),
        "file" to MentionCatalogPage(listOf(fileItem)),
    )

    private fun field(text: String, caret: Int = text.length) =
        TextFieldValue(text, TextRange(caret))

    @Test
    fun wholePromptSlashAndChineseCommaScopeToCommandsAndShortcuts() {
        for (trigger in listOf("/", "、")) {
            val bare = Mentions.trigger(field(trigger))
            assertEquals(Mentions.Trigger(0, 1, "", "cmd"), bare)
            val rows = Mentions.rows(MentionLevel.Root, catalogs, bare!!)
            assertEquals(listOf("shortcut-review", "shortcut-ask", "compact"), rows.map { it.path })

            val filtered = Mentions.trigger(field("${trigger}comp"))
            assertEquals(Mentions.Trigger(0, 5, "comp", "cmd"), filtered)
            assertEquals(listOf("compact"), Mentions.rows(MentionLevel.Root, catalogs, filtered!!).map { it.path })
        }
    }

    @Test
    fun inlineSlashAndChineseCommaScopeToPromptShortcutsOnly() {
        val cases = listOf(
            Triple("hello /", 7, Mentions.Trigger(6, 7, "", "shortcut")),
            Triple("hello /rev", 10, Mentions.Trigger(6, 10, "rev", "shortcut")),
            Triple("hello /rev world", 10, Mentions.Trigger(6, 10, "rev", "shortcut")),
            Triple("hello /world", 7, Mentions.Trigger(6, 7, "", "shortcut")),
            Triple("hello /revworld", 10, Mentions.Trigger(6, 10, "rev", "shortcut")),
            Triple("/ world", 1, Mentions.Trigger(0, 1, "", "shortcut")),
            Triple("/rev world", 4, Mentions.Trigger(0, 4, "rev", "shortcut")),
            Triple("line1\n/rev", 10, Mentions.Trigger(6, 10, "rev", "shortcut")),
            Triple("  /rev", 6, Mentions.Trigger(2, 6, "rev", "shortcut")),
            Triple("😀 /rev", 7, Mentions.Trigger(3, 7, "rev", "shortcut")),
            Triple("请帮我 /rev 一下", 8, Mentions.Trigger(4, 8, "rev", "shortcut")),
            Triple("请帮我 、", 5, Mentions.Trigger(4, 5, "", "shortcut")),
            Triple("请帮我 、rev 一下", 8, Mentions.Trigger(4, 8, "rev", "shortcut")),
            Triple("、 world", 1, Mentions.Trigger(0, 1, "", "shortcut")),
            Triple("第一行\n、rev", 8, Mentions.Trigger(4, 8, "rev", "shortcut")),
        )
        for ((text, caret, expected) in cases) {
            assertEquals("Mismatch for $text @ $caret", expected, Mentions.trigger(field(text, caret)))
        }

        // Inline `/` and `、` list only prompt shortcuts and exclude agent commands.
        for (text in listOf("hello /", "请帮我 、", "/ world", "、 world")) {
            val caret = if (text.startsWith("/") || text.startsWith("、")) 1 else text.length
            val trigger = Mentions.trigger(field(text, caret))!!
            assertEquals(
                listOf("shortcut-review", "shortcut-ask"),
                Mentions.rows(MentionLevel.Root, catalogs, trigger).map { it.path },
            )
        }

        // Mid-text command queries produce no rows so the panel stays hidden.
        for (text in listOf("hello /compact", "请帮我 、compact", "read /tmp")) {
            val trigger = Mentions.trigger(field(text))!!
            assertTrue(Mentions.rows(MentionLevel.Root, catalogs, trigger).isEmpty())
        }

        // Mid-text slash with only commands in catalog produces no rows.
        val commandsOnly = mapOf("cmd" to MentionCatalogPage(listOf(compactCommand)))
        val inline = Mentions.trigger(field("hello /"))!!
        assertTrue(Mentions.rows(MentionLevel.Root, commandsOnly, inline).isEmpty())
    }

    @Test
    fun urlsPathsPunctuationAndChineseEnumerationDoNotTrigger() {
        val blocked = listOf(
            "https://example.com" to 7,
            "https://example.com" to 8,
            "https://example.com/foo" to 20,
            "https://example.com/foo" to 23,
            "http://localhost:3000/api" to 25,
            "src/app" to 7,
            "foo/bar" to 7,
            "打开/关闭" to 5,
            "苹果、香蕉" to 3,
            "苹果、香蕉" to 5,
            "、a、b" to 4,
            "2026/12/14" to 10,
            "foo,/rev" to 8,
            "(/rev" to 5,
            "/tmp/file" to 1,
            "/tmp/file" to 4,
            "/tmp/file" to 9,
            "read /tmp/file" to 6,
            "read /tmp/file" to 9,
            "read /tmp/file" to 14,
            "/rev " to 5,
            "hello / " to 8,
            "价格￥100" to 6,
            "100¥" to 4,
            "mail@host" to 9,
            "@auth " to 6,
        )
        for ((text, caret) in blocked) {
            assertNull("Must not trigger on $text @ $caret", Mentions.trigger(field(text, caret)))
        }
        // Non-collapsed selection must not trigger.
        assertNull(Mentions.trigger(TextFieldValue("hello /rev", TextRange(6, 10))))
    }

    @Test
    fun chineseSkillTriggersAndShortcutNamespaceMatchWeb() {
        for (symbol in listOf("$", "￥", "¥")) {
            val trigger = Mentions.trigger(field("请用 ${symbol}auth 检查", 8))
            assertEquals(Mentions.Trigger(3, 8, "auth", "skill"), trigger)
            val rows = Mentions.rows(MentionLevel.Root, catalogs, trigger!!)
            assertEquals(listOf("/skills/auth/SKILL.md"), rows.map { it.path })
            val inserted = Mentions.insert(field("请用 ${symbol}auth 检查", 8), trigger, skillItem)
            assertEquals("请用 \$auth-review 检查", inserted.text)
            assertEquals(TextRange(16), inserted.selection)
        }

        val nsTrigger = Mentions.trigger(field("hello @shortcut:rev"))
        assertEquals(Mentions.Trigger(6, 19, "rev", "shortcut"), nsTrigger)
        assertEquals(
            listOf("shortcut-review"),
            Mentions.rows(MentionLevel.Root, catalogs, nsTrigger!!).map { it.path },
        )
    }

    @Test
    fun midTextReplacementPreservesSurroundingTextAndAvoidsDoubleSpaces() {
        // Space after `/rev`: absorbs existing space so no double space is created, caret sits before trailing text.
        val midWithSpace = field("hello /rev world", 10)
        val afterMidSpace = Mentions.insertText(midWithSpace, Mentions.trigger(midWithSpace)!!, "Review the diff")
        assertEquals("hello Review the diff world", afterMidSpace.text)
        assertEquals(TextRange(22), afterMidSpace.selection)
        assertNull(Mentions.trigger(afterMidSpace))

        // No space after `/rev`: inserts a single separating space before trailing word.
        val midNoSpace = field("hello /revworld", 10)
        val afterMidNoSpace = Mentions.insertText(midNoSpace, Mentions.trigger(midNoSpace)!!, "Review the diff")
        assertEquals("hello Review the diff world", afterMidNoSpace.text)
        assertEquals(TextRange(22), afterMidNoSpace.selection)

        // End of text: appends trailing space and places caret at end.
        val atEnd = field("hello /rev")
        val afterEnd = Mentions.insertText(atEnd, Mentions.trigger(atEnd)!!, "Review the diff")
        assertEquals("hello Review the diff ", afterEnd.text)
        assertEquals(TextRange(22), afterEnd.selection)

        // Leading `/rev` with trailing text: replaces only `/rev`.
        val atStart = field("/rev world", 4)
        val afterStart = Mentions.insertText(atStart, Mentions.trigger(atStart)!!, "Review the diff")
        assertEquals("Review the diff world", afterStart.text)
        assertEquals(TextRange(16), afterStart.selection)

        // Multiline and Emoji/CJK with Chinese `、`: replaces only the active token.
        val cjk = field("第一行\n请帮我 😀 、rev 一下", 15)
        val afterCjk = Mentions.insertText(cjk, Mentions.trigger(cjk)!!, "Review the diff")
        assertEquals("第一行\n请帮我 😀 Review the diff 一下", afterCjk.text)
        assertEquals(TextRange(27), afterCjk.selection)

        // Body already ending with a space does not double-space.
        val trailingSpaceBody = Mentions.insertText(midWithSpace, Mentions.trigger(midWithSpace)!!, "Review the diff ")
        assertEquals("hello Review the diff world", trailingSpaceBody.text)
        assertEquals(TextRange(22), trailingSpaceBody.selection)

        // Body ending in a `@file` token mid-text does not re-trigger `@` after insertion.
        val chipEnd = field("before /chk after", 11)
        val afterChipEnd = Mentions.insertText(chipEnd, Mentions.trigger(chipEnd)!!, "Inspect @src/app.ts")
        assertEquals("before Inspect @src/app.ts after", afterChipEnd.text)
        assertEquals(TextRange(27), afterChipEnd.selection)
        assertNull(Mentions.trigger(afterChipEnd))

        // Whole-prompt `、` command commits `/compact `.
        val cnCmd = field("、comp")
        val afterCnCmd = Mentions.insert(cnCmd, Mentions.trigger(cnCmd)!!, compactCommand)
        assertEquals("/compact ", afterCnCmd.text)
        assertEquals(TextRange(9), afterCnCmd.selection)
    }
}

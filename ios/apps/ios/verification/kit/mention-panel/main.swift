import ChatKit
import LodyCore
import UIKit

@MainActor func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 2) {
  let deadline = Date().addingTimeInterval(timeout)
  while !condition() && Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
  }
}

// 1. Trigger detection and boundary matrix (whole-prompt vs inline slash, URLs, paths, CJK, emoji).
precondition(
  ChatMentionPanel.activeTrigger(text: "/", selection: NSRange(location: 1, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 0, length: 1), trigger: "/", query: "", scoped: "cmd"),
  "Bare leading slash must scope to commands + shortcuts"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "/compact", selection: NSRange(location: 8, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 0, length: 8), trigger: "/", query: "compact", scoped: "cmd"),
  "Whole-prompt slash command must scope to commands + shortcuts"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "/shortcut:rev", selection: NSRange(location: 13, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 0, length: 13), trigger: "/", query: "shortcut:rev", scoped: "cmd"),
  "Whole-prompt /shortcut: prefix must match"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "hello /", selection: NSRange(location: 7, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 6, length: 1), trigger: "/", query: "", scoped: "shortcut"),
  "Inline slash after space must scope to prompt shortcuts only"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "hello /rev", selection: NSRange(location: 10, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 6, length: 4), trigger: "/", query: "rev", scoped: "shortcut"),
  "Inline slash query after existing text must match"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "hello /rev world", selection: NSRange(location: 10, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 6, length: 4), trigger: "/", query: "rev", scoped: "shortcut"),
  "Mid-text slash before trailing space and text must scope to prompt shortcuts"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "hello /world", selection: NSRange(location: 7, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 6, length: 1), trigger: "/", query: "", scoped: "shortcut"),
  "Mid-text slash directly before next word must still trigger"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "hello /revworld", selection: NSRange(location: 10, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 6, length: 4), trigger: "/", query: "rev", scoped: "shortcut"),
  "Mid-text slash filter directly before next word must match only prefix up to caret"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "/ world", selection: NSRange(location: 1, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 0, length: 1), trigger: "/", query: "", scoped: "shortcut"),
  "Leading slash with trailing text must scope to prompt shortcuts, not slash commands"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "/rev world", selection: NSRange(location: 4, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 0, length: 4), trigger: "/", query: "rev", scoped: "shortcut"),
  "Leading /query with trailing text must scope to prompt shortcuts, not slash commands"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "line1\n/rev", selection: NSRange(location: 10, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 6, length: 4), trigger: "/", query: "rev", scoped: "shortcut"),
  "Slash at start of a later line must trigger inline prompt shortcuts"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "  /rev", selection: NSRange(location: 6, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 2, length: 4), trigger: "/", query: "rev", scoped: "shortcut"),
  "Slash after leading spaces must scope to prompt shortcuts"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "😀 /rev", selection: NSRange(location: 7, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 3, length: 4), trigger: "/", query: "rev", scoped: "shortcut"),
  "Emoji before inline slash must preserve UTF-16 NSRange"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "请帮我 /rev 一下", selection: NSRange(location: 8, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 4, length: 4), trigger: "/", query: "rev", scoped: "shortcut"),
  "CJK text before and after inline slash must preserve UTF-16 NSRange"
)
// Chinese IME aliases aligned with Web: `、` for commands/shortcuts, `￥` and `¥` for skills.
precondition(
  ChatMentionPanel.activeTrigger(text: "、", selection: NSRange(location: 1, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 0, length: 1), trigger: "、", query: "", scoped: "cmd"),
  "Whole-prompt Chinese ideographic comma must scope to commands + shortcuts"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "、comp", selection: NSRange(location: 5, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 0, length: 5), trigger: "、", query: "comp", scoped: "cmd"),
  "Whole-prompt Chinese command query must scope to commands + shortcuts"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "请帮我 、rev 一下", selection: NSRange(location: 8, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 4, length: 4), trigger: "、", query: "rev", scoped: "shortcut"),
  "Inline Chinese ideographic comma after whitespace must scope to prompt shortcuts only"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "、 world", selection: NSRange(location: 1, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 0, length: 1), trigger: "、", query: "", scoped: "shortcut"),
  "Leading Chinese ideographic comma with trailing text must scope to shortcuts only"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "请帮我 ￥auth", selection: NSRange(location: 9, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 4, length: 5), trigger: "￥", query: "auth", scoped: "skill"),
  "Fullwidth yen sign must open skills"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "请帮我 ¥auth", selection: NSRange(location: 9, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 4, length: 5), trigger: "¥", query: "auth", scoped: "skill"),
  "Yen sign must open skills"
)

// Non-triggering boundaries: URLs, paths, punctuation-adjacent, CJK-adjacent, whitespace-terminated, non-empty selection.
for (text, location) in [
  ("https://example.com", 7),
  ("https://example.com", 8),
  ("https://example.com/foo", 20),
  ("https://example.com/foo", 23),
  ("http://localhost:3000/api", 25),
  ("src/app", 7),
  ("foo/bar", 7),
  ("打开/关闭", 5),
  ("苹果、香蕉", 3),
  ("苹果、香蕉", 5),
  ("价格￥100", 6),
  ("100¥", 4),
  ("、a、b", 4),
  ("2026/12/14", 10),
  ("foo,/rev", 8),
  ("(/rev", 5),
  ("/tmp/file", 1),
  ("/tmp/file", 4),
  ("/tmp/file", 9),
  ("read /tmp/file", 6),
  ("read /tmp/file", 9),
  ("read /tmp/file", 14),
  ("/rev ", 5),
  ("hello / ", 8),
  ("mail@host", 9),
  ("@auth ", 6),
] {
  precondition(
    ChatMentionPanel.activeRange(text: text, selection: NSRange(location: location, length: 0)) == nil,
    "Must not trigger on \(text.debugDescription) at \(location)"
  )
}
precondition(
  ChatMentionPanel.activeRange(text: "hello /rev", selection: NSRange(location: 6, length: 4)) == nil,
  "Non-collapsed selection must not trigger"
)
precondition(
  ChatMentionPanel.activeTrigger(text: "😀 @auth", selection: NSRange(location: 8, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 3, length: 5), trigger: "@", query: "auth", scoped: nil)
)
precondition(
  ChatMentionPanel.activeTrigger(text: "hello @shortcut:rev", selection: NSRange(location: 19, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 6, length: 13), trigger: "@", query: "rev", scoped: "shortcut")
)
precondition(
  ChatMentionPanel.activeTrigger(text: "😀 $auth", selection: NSRange(location: 8, length: 0))
    == ChatMentionPanel.ActiveTrigger(range: NSRange(location: 3, length: 5), trigger: "$", query: "auth", scoped: "skill")
)
print("PASS: activeRange and activeTrigger boundaries (inline slash, whole-prompt slash, URLs, paths, emoji, CJK)")

// 2. Panel visibility, filtering, command vs shortcut scoping, and autocorrection behavior.
let reviewShortcut = ChatMentionItem(
  path: "shortcut-review",
  name: "/shortcut:review",
  kind: "cmd",
  subtitle: "Review Diff",
  insertText: "/shortcut:review"
)
let askShortcut = ChatMentionItem(
  path: "shortcut-ask",
  name: "/shortcut:ask",
  kind: "cmd",
  subtitle: "Ask Helper",
  insertText: "/shortcut:ask"
)
let checkShortcut = ChatMentionItem(
  path: "shortcut-check",
  name: "/shortcut:check",
  kind: "cmd",
  subtitle: "Check App File",
  insertText: "/shortcut:check"
)
let compactCommand = ChatMentionItem(
  path: "compact",
  name: "compact",
  kind: "cmd",
  subtitle: "Compact conversation",
  insertText: "/compact"
)
let roleItem = ChatMentionItem(
  path: "role-reviewer",
  name: "Reviewer",
  kind: "role",
  subtitle: "Code reviewer",
  insertText: "@role:role-reviewer",
  emoji: "🧪"
)
let fileItem = ChatMentionItem(
  path: "src/app.ts",
  name: "app.ts",
  kind: "file",
  subtitle: "src",
  insertText: "@src/app.ts"
)
let skillItem = ChatMentionItem(
  path: "/skills/auth/SKILL.md",
  name: "auth-review",
  kind: "skill",
  subtitle: "Review authentication",
  insertText: "$auth-review"
)
let catalog = [compactCommand, reviewShortcut, askShortcut, checkShortcut, roleItem, fileItem, skillItem]

let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
let host = UIViewController()
window.rootViewController = host
window.isHidden = false
let editorView = ChatComposerInput.makeEditorView()
let input = editorView.textView as! ChatComposerInput
editorView.frame = CGRect(x: 0, y: 120, width: 390, height: 140)
let panel = ChatMentionPanel(frame: CGRect(x: 0, y: 300, width: 390, height: ChatMentionPanel.dockHeight))
host.view.addSubview(editorView)
host.view.addSubview(panel)
precondition(input.becomeFirstResponder(), "Composer input must accept focus")

@MainActor func syncPanel(items: [ChatMentionItem] = catalog) {
  panel.update(input: input, items: items, enabled: true)
}

panel.onChange = { syncPanel() }

// Whole-prompt `/` lists prompt shortcuts first, then agent commands.
input.text = "/"
input.selectedRange = NSRange(location: 1, length: 0)
syncPanel()
precondition(panel.showing, "Whole-prompt slash must show panel")
precondition(
  panel.rows(for: .root).map(\.path) == ["shortcut-review", "shortcut-ask", "shortcut-check", "compact"],
  "Whole-prompt slash must list shortcuts before agent commands, got \(panel.rows(for: .root).map(\.path))"
)

// Whole-prompt `/comp` matches agent command.
input.text = "/comp"
input.selectedRange = NSRange(location: 5, length: 0)
syncPanel()
precondition(panel.showing && panel.rows(for: .root).map(\.path) == ["compact"])

// Mid-text `hello /` lists ONLY prompt shortcuts (never agent commands).
input.text = "hello /"
input.selectedRange = NSRange(location: 7, length: 0)
syncPanel()
precondition(panel.showing, "Mid-text slash must show prompt shortcuts")
precondition(
  panel.rows(for: .root).map(\.path) == ["shortcut-review", "shortcut-ask", "shortcut-check"],
  "Mid-text slash must exclude agent commands, got \(panel.rows(for: .root).map(\.path))"
)

// Mid-text filtering by query works.
input.text = "hello /rev world"
input.selectedRange = NSRange(location: 10, length: 0)
syncPanel()
precondition(
  panel.showing && panel.rows(for: .root).map(\.path) == ["shortcut-review"],
  "Expected filtered shortcut-review only, got showing=\(panel.showing) rows=\(panel.rows(for: .root).map(\.path))"
)

// Mid-text `/compact` stays hidden (commands cannot trigger mid-text) and keeps default autocorrection.
input.text = "hello /compact"
input.selectedRange = NSRange(location: 14, length: 0)
syncPanel()
precondition(!panel.showing && input.autocorrectionType == .default, "Mid-text slash command must not open panel or disable autocorrection")

// Mid-text `read /tmp` with no matching shortcut stays hidden and keeps default autocorrection.
input.text = "read /tmp"
input.selectedRange = NSRange(location: 9, length: 0)
syncPanel()
precondition(!panel.showing && input.autocorrectionType == .default, "Unmatched inline slash path must stay hidden")

// Mid-text `/` when catalog has only agent commands (no shortcuts) stays hidden.
input.text = "hello /"
input.selectedRange = NSRange(location: 7, length: 0)
syncPanel(items: [compactCommand, fileItem])
precondition(!panel.showing, "Mid-text slash without shortcuts must stay hidden")

// Leading `/` with trailing text offers only prompt shortcuts, never agent commands.
input.text = "/ world"
input.selectedRange = NSRange(location: 1, length: 0)
syncPanel()
precondition(
  panel.showing && panel.rows(for: .root).map(\.path) == ["shortcut-review", "shortcut-ask", "shortcut-check"],
  "Leading slash with trailing text must offer only shortcuts"
)

// URL slash stays hidden.
input.text = "Check https://example.com/"
input.selectedRange = NSRange(location: (input.text as NSString).length, length: 0)
syncPanel()
precondition(!panel.showing, "URL slash must not open mention panel")

// Drilling into a category from `@` and moving to mid-text `/rev` pops back to root and shows shortcuts.
input.text = "@"
input.selectedRange = NSRange(location: 1, length: 0)
syncPanel()
panel.choose(ChatMentionItem(path: "file", name: "Files", kind: "category", subtitle: ""))
input.text = "hello /rev"
input.selectedRange = NSRange(location: 10, length: 0)
syncPanel()
precondition(panel.showing && panel.scoped == "shortcut" && panel.rows(for: .root).map(\.path) == ["shortcut-review"])
print("PASS: panel visibility, mid-text shortcut filtering, command exclusion, and navigation reset")

// 3. Real Lexical mid-text shortcut insertion, cursor placement, reference chips, and fallback behavior.
func makeShortcut(id: String, slug: String, prompt: String, mentions: [RuntimeContract.PromptShortcutMention] = []) -> RuntimeContract.PromptShortcut {
  RuntimeContract.PromptShortcut(
    v: 1,
    id: id,
    workspaceId: "ws-1",
    ownerUserId: "user-1",
    visibility: .private,
    name: slug,
    emoji: nil,
    slug: slug,
    description: nil,
    scope: RuntimeContract.PromptShortcutScope(),
    revision: "rev-1",
    createdAt: 1,
    updatedAt: 1,
    prompt: prompt,
    mentions: mentions
  )
}

var shortcutBodies: [String: RuntimeContract.PromptShortcut] = [
  "shortcut-review": makeShortcut(id: "shortcut-review", slug: "review", prompt: "Review the diff"),
  "shortcut-ask": makeShortcut(
    id: "shortcut-ask",
    slug: "ask",
    prompt: "Ask @Reviewer about @src/app.ts\nCarefully",
    mentions: [
      RuntimeContract.PromptShortcutMention(
        start: 4,
        end: 13,
        label: "@Reviewer",
        target: .agentRole(.init(agentRoleId: "role-reviewer"))
      ),
      RuntimeContract.PromptShortcutMention(
        start: 20,
        end: 31,
        label: "@src/app.ts",
        target: .file(.init(project: .github(.init(repository: "LodyAI/Lody")), path: "src/app.ts"))
      ),
    ]
  ),
  "shortcut-check": makeShortcut(
    id: "shortcut-check",
    slug: "check",
    prompt: "Inspect @src/app.ts",
    mentions: [
      RuntimeContract.PromptShortcutMention(
        start: 8,
        end: 19,
        label: "@src/app.ts",
        target: .file(.init(project: .github(.init(repository: "LodyAI/Lody")), path: "src/app.ts"))
      ),
    ]
  ),
]

panel.loadShortcut = { id in
  guard let body = shortcutBodies[id] else { throw CocoaError(.fileNoSuchFile) }
  return body
}

// 3a. Mid-text with following space: replaces only `/rev` without doubling the space, places caret before trailing text.
input.text = "hello /rev world"
input.selectedRange = NSRange(location: 10, length: 0)
syncPanel()
panel.choose(reviewShortcut)
waitUntil { input.text == "hello Review the diff world" }
precondition(input.text == "hello Review the diff world", "Expected clean single-space mid-text replacement, got \(input.text.debugDescription)")
precondition(input.selectedRange == NSRange(location: 22, length: 0), "Caret must sit right before trailing text, got \(input.selectedRange)")
precondition(!panel.showing, "Panel must close after shortcut insertion")
input.insertText("now ")
precondition(input.text == "hello Review the diff now world", "Subsequent typing must insert at caret before trailing text, got \(input.text.debugDescription)")

// 3b. Mid-text without following space: adds a single separating space and preserves trailing word.
input.text = "hello /revworld"
input.selectedRange = NSRange(location: 10, length: 0)
syncPanel()
panel.choose(reviewShortcut)
waitUntil { input.text == "hello Review the diff world" }
precondition(input.text == "hello Review the diff world", "Expected separating space before trailing word, got \(input.text.debugDescription)")
precondition(input.selectedRange == NSRange(location: 22, length: 0), "Caret must sit after inserted space, got \(input.selectedRange)")

// 3c. End-of-text after existing words: appends trailing space and places caret at end.
input.text = "hello /rev"
input.selectedRange = NSRange(location: 10, length: 0)
syncPanel()
panel.choose(reviewShortcut)
waitUntil { input.text == "hello Review the diff " }
precondition(input.text == "hello Review the diff ", "Expected trailing space at end of input, got \(input.text.debugDescription)")
precondition(input.selectedRange == NSRange(location: 22, length: 0))

// 3d. Leading `/rev` before existing text: replaces only `/rev` and keeps trailing text intact.
input.text = "/rev world"
input.selectedRange = NSRange(location: 4, length: 0)
syncPanel()
panel.choose(reviewShortcut)
waitUntil { input.text == "Review the diff world" }
precondition(input.text == "Review the diff world", "Expected leading replacement with trailing text preserved, got \(input.text.debugDescription)")
precondition(input.selectedRange == NSRange(location: 16, length: 0))

// 3e. Multiline mid-text replacement preserves surrounding lines.
input.text = "line 1\nhello /rev world\nline 3"
input.selectedRange = NSRange(location: 17, length: 0)
syncPanel()
panel.choose(reviewShortcut)
waitUntil { input.text == "line 1\nhello Review the diff world\nline 3" }
precondition(input.text == "line 1\nhello Review the diff world\nline 3", "Multiline replacement failed: \(input.text.debugDescription)")
precondition(input.selectedRange == NSRange(location: 29, length: 0), "Multiline caret wrong: \(input.selectedRange)")

// 3f. Emoji & CJK mid-text replacement preserves exact UTF-16 ranges and surrounding text.
// `请帮我 ` (4) + `😀` (2 UTF-16) + ` ` (1) + `/rev` (4) = 11.
input.text = "请帮我 😀 /rev 一下"
input.selectedRange = NSRange(location: 11, length: 0)
syncPanel()
panel.choose(reviewShortcut)
waitUntil { input.text == "请帮我 😀 Review the diff 一下" }
precondition(input.text == "请帮我 😀 Review the diff 一下", "Emoji/CJK replacement failed: \(input.text.debugDescription)")
precondition(input.selectedRange == NSRange(location: 23, length: 0), "Emoji/CJK caret wrong: \(input.selectedRange)")

// 3g. Mid-text shortcut with Agent Role + file chip + newline, after an existing chip.
input.text = ""
input.insertReference("@src/first.ts", replacing: NSRange(location: 0, length: 0))
input.insertText("/ask after")
// `@src/first.ts ` is 14 UTF-16 units; `/ask` is 4 units → caret at 18.
input.selectedRange = NSRange(location: 18, length: 0)
syncPanel()
precondition(panel.showing && panel.rows(for: .root).map(\.path) == ["shortcut-ask"])
panel.choose(askShortcut)
waitUntil { input.text.contains("Carefully") }
precondition(
  input.text == "@src/first.ts Ask 🧪 Reviewer about @src/app.ts\nCarefully after",
  "Rich shortcut mid-text text mismatch: \(input.text.debugDescription)"
)
precondition(
  input.markdown == "@src/first.ts Ask @role:role-reviewer about @src/app.ts\nCarefully after",
  "Rich shortcut mid-text markdown mismatch: \(input.markdown.debugDescription)"
)
precondition(
  input.referenceTokens == ["@src/first.ts", "🧪 Reviewer", "@src/app.ts"],
  "Existing and inserted chips must all survive: \(input.referenceTokens)"
)
precondition(!panel.showing, "Panel must stay closed after rich shortcut insertion")

// 3h. Mid-text shortcut ending in `@src/app.ts` chip must NOT reopen `@` panel.
input.text = "before /chk after"
input.selectedRange = NSRange(location: 11, length: 0)
syncPanel()
panel.choose(checkShortcut)
waitUntil { input.text == "before Inspect @src/app.ts after" }
precondition(input.text == "before Inspect @src/app.ts after", "Chip-ending shortcut mismatch: \(input.text.debugDescription)")
precondition(input.selectedRange == NSRange(location: 27, length: 0), "Caret after chip-ending shortcut wrong: \(input.selectedRange)")
precondition(!panel.showing, "Chip-ending shortcut must not reopen mention panel")

// 3i. Failed shortcut body read falls back to `/shortcut:<slug>` token mid-text without corrupting surrounding text.
shortcutBodies.removeValue(forKey: "shortcut-review")
input.text = "before /rev after"
input.selectedRange = NSRange(location: 11, length: 0)
syncPanel()
panel.choose(reviewShortcut)
waitUntil { input.text == "before /shortcut:review after" }
precondition(input.text == "before /shortcut:review after", "Fallback token mid-text mismatch: \(input.text.debugDescription)")
precondition(input.referenceTokens == ["/shortcut:review"], "Fallback shortcut must insert a reference chip")
precondition(input.selectedRange == NSRange(location: 24, length: 0))

// 3j. Whole-prompt slash command (both `/` and `、`) inserts `/compact ` cleanly.
input.text = "/comp"
input.selectedRange = NSRange(location: 5, length: 0)
syncPanel()
panel.choose(compactCommand)
precondition(input.text == "/compact ", "Slash command insertion mismatch: \(input.text.debugDescription)")
precondition(input.referenceTokens == ["/compact"])

input.text = "、comp"
input.selectedRange = NSRange(location: 5, length: 0)
syncPanel()
precondition(panel.showing && panel.rows(for: .root).map(\.path) == ["compact"])
panel.choose(compactCommand)
precondition(input.text == "/compact ", "Chinese ideographic comma command insertion mismatch: \(input.text.debugDescription)")

// 3j2. Inline Chinese `、` triggers prompt shortcuts (never commands) and replaces cleanly mid-text.
shortcutBodies["shortcut-review"] = makeShortcut(id: "shortcut-review", slug: "review", prompt: "Review the diff")
input.text = "请帮我 、compact"
input.selectedRange = NSRange(location: (input.text as NSString).length, length: 0)
syncPanel()
precondition(!panel.showing, "Inline Chinese ideographic comma must not offer agent commands")

input.text = "请帮我 、rev 一下"
input.selectedRange = NSRange(location: 8, length: 0)
syncPanel()
precondition(panel.showing && panel.rows(for: .root).map(\.path) == ["shortcut-review"])
panel.choose(reviewShortcut)
waitUntil { input.text == "请帮我 Review the diff 一下" }
precondition(input.text == "请帮我 Review the diff 一下", "Inline Chinese shortcut replacement mismatch: \(input.text.debugDescription)")
precondition(input.selectedRange == NSRange(location: 20, length: 0))

// 3j3. Chinese skill triggers (`￥` / `¥`) open skills and commit `$skill`.
for trigger in ["￥", "¥"] {
  input.text = "请用 \(trigger)auth 检查"
  input.selectedRange = NSRange(location: 8, length: 0)
  syncPanel()
  precondition(panel.showing && panel.rows(for: .root).map(\.path) == ["/skills/auth/SKILL.md"])
  panel.choose(skillItem)
  precondition(input.text == "请用 $auth-review 检查", "Skill alias \(trigger) insertion mismatch: \(input.text.debugDescription)")
  precondition(input.selectedRange == NSRange(location: 16, length: 0))
}

// 3k. Async shortcut load is ignored if caret moves before it resolves.
var resumeSlowLoad: (() -> Void)?
panel.loadShortcut = { id in
  await withCheckedContinuation { continuation in
    resumeSlowLoad = { continuation.resume() }
  }
  return makeShortcut(id: id, slug: "review", prompt: "Should not insert")
}
input.text = "before /rev after"
input.selectedRange = NSRange(location: 11, length: 0)
syncPanel()
panel.choose(reviewShortcut)
waitUntil { resumeSlowLoad != nil }
input.selectedRange = NSRange(location: 0, length: 0)
resumeSlowLoad?()
RunLoop.main.run(until: Date().addingTimeInterval(0.1))
precondition(input.text == "before /rev after", "Stale shortcut load must be ignored when caret moved")

print("PASS: mid-text prompt shortcut replacement, cursor placement, reference chips, fallback, and stale-load guard")

import ChatKit
import LodyCore
import UIKit

@MainActor func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 2) {
  let deadline = Date().addingTimeInterval(timeout)
  while !condition() && Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
  }
}

// 1. Unit tests: trigger boundaries, scope typing, and replacement planning.
let positiveTriggers: [(String, Int, ChatMentionPanel.ActiveTrigger)] = [
  ("/", 1, .init(range: NSRange(location: 0, length: 1), query: "", scope: .slashWholePrompt)),
  ("/compact", 8, .init(range: NSRange(location: 0, length: 8), query: "compact", scope: .slashWholePrompt)),
  ("、comp", 5, .init(range: NSRange(location: 0, length: 5), query: "comp", scope: .slashWholePrompt)),
  ("hello /", 7, .init(range: NSRange(location: 6, length: 1), query: "", scope: .category(.shortcut))),
  ("hello /rev world", 10, .init(range: NSRange(location: 6, length: 4), query: "rev", scope: .category(.shortcut))),
  ("hello /revworld", 10, .init(range: NSRange(location: 6, length: 4), query: "rev", scope: .category(.shortcut))),
  ("/ world", 1, .init(range: NSRange(location: 0, length: 1), query: "", scope: .category(.shortcut))),
  ("line1\n/rev", 10, .init(range: NSRange(location: 6, length: 4), query: "rev", scope: .category(.shortcut))),
  ("😀 /rev", 7, .init(range: NSRange(location: 3, length: 4), query: "rev", scope: .category(.shortcut))),
  ("请帮我 、rev 一下", 8, .init(range: NSRange(location: 4, length: 4), query: "rev", scope: .category(.shortcut))),
  ("请帮我 ￥auth", 9, .init(range: NSRange(location: 4, length: 5), query: "auth", scope: .category(.skill))),
  ("请帮我 ¥auth", 9, .init(range: NSRange(location: 4, length: 5), query: "auth", scope: .category(.skill))),
  ("hello @shortcut:rev", 19, .init(range: NSRange(location: 6, length: 13), query: "rev", scope: .category(.shortcut))),
  ("hello @cmd:comp", 15, .init(range: NSRange(location: 6, length: 9), query: "comp", scope: .category(.cmd))),
]
for (text, caret, expected) in positiveTriggers {
  let actual = ChatMentionPanel.activeTrigger(text: text, selection: NSRange(location: caret, length: 0))
  precondition(actual == expected, "Expected \(expected) for \(text.debugDescription) @ \(caret), got \(String(describing: actual))")
}

let blockedTriggers: [(String, Int)] = [
  ("https://example.com/foo", 20), ("https://example.com/foo", 23),
  ("src/app", 7), ("打开/关闭", 5), ("苹果、香蕉", 3), ("苹果、香蕉", 5), ("、a、b", 4),
  ("foo,/rev", 8), ("(/rev", 5),
  ("/tmp/file", 1), ("/tmp/file", 4), ("/tmp/file", 9), ("read /tmp/file", 9),
  ("价格￥100", 6), ("100¥", 4), ("/rev ", 5), ("mail@host", 9),
]
for (text, caret) in blockedTriggers {
  precondition(ChatMentionPanel.activeTrigger(text: text, selection: NSRange(location: caret, length: 0)) == nil,
               "Must not trigger on \(text.debugDescription) @ \(caret)")
}
precondition(ChatMentionPanel.activeTrigger(text: "hello /rev", selection: NSRange(location: 6, length: 4)) == nil)

// Replacement planner: single-space absorption, trailing-space dedup, and 32,000-char UTF-16 cap.
let plain = [ChatComposerSegment(text: "Review")]
precondition(ChatComposerReplacement.plan(segments: plain, in: "hi /r end", replacing: NSRange(location: 3, length: 2))?.range == NSRange(location: 3, length: 3))
precondition(ChatComposerReplacement.plan(segments: plain, in: "hi /rend", replacing: NSRange(location: 3, length: 2))?.range == NSRange(location: 3, length: 2))
precondition(ChatComposerReplacement.plan(segments: [ChatComposerSegment(text: "Review ")], in: "hi /r end", replacing: NSRange(location: 3, length: 2))?.appendTrailingSpace == false)
precondition(ChatComposerReplacement.plan(segments: [ChatComposerSegment(text: "@a", reference: true)], in: "hi /r", replacing: NSRange(location: 3, length: 2))?.appendTrailingSpace == true)
let limit = ChatShortcutInsertion.maxPromptUTF16Length
let nearLimit = String(repeating: "a", count: limit - 3) + "/r"
precondition(ChatComposerReplacement.plan(segments: [ChatComposerSegment(text: "12")], in: nearLimit, replacing: NSRange(location: limit - 3, length: 2))?.resultingUTF16Length == limit)
precondition(ChatComposerReplacement.plan(segments: [ChatComposerSegment(text: "123")], in: nearLimit, replacing: NSRange(location: limit - 3, length: 2)) == nil)
precondition(ChatComposerReplacement.plan(segments: plain, in: "hi", replacing: NSRange(location: 0, length: 5)) == nil)
print("PASS: unit trigger boundaries, typed scopes, and replacement planner")

// 2. End-to-end panel & Lexical composer behavior.
let reviewShortcut = ChatMentionItem(path: "shortcut-review", name: "/shortcut:review", kind: "cmd", subtitle: "Review Diff", insertText: "/shortcut:review")
let askShortcut = ChatMentionItem(path: "shortcut-ask", name: "/shortcut:ask", kind: "cmd", subtitle: "Ask Helper", insertText: "/shortcut:ask")
let checkShortcut = ChatMentionItem(path: "shortcut-check", name: "/shortcut:check", kind: "cmd", subtitle: "Check App", insertText: "/shortcut:check")
let compactCommand = ChatMentionItem(path: "compact", name: "compact", kind: "cmd", subtitle: "Compact", insertText: "/compact")
let roleItem = ChatMentionItem(path: "role-reviewer", name: "Reviewer", kind: "role", subtitle: "Reviewer", insertText: "@role:role-reviewer", emoji: "🧪")
let fileItem = ChatMentionItem(path: "src/app.ts", name: "app.ts", kind: "file", subtitle: "src", insertText: "@src/app.ts")
let skillItem = ChatMentionItem(path: "/skills/auth/SKILL.md", name: "auth-review", kind: "skill", subtitle: "Auth", insertText: "$auth-review")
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
precondition(input.becomeFirstResponder())

@MainActor func syncPanel(_ items: [ChatMentionItem] = catalog) { panel.update(input: input, items: items, enabled: true) }
@MainActor func expectPanel(_ text: String, at caret: Int? = nil, items: [ChatMentionItem] = catalog, showing: Bool, paths: [String] = []) {
  input.text = text
  input.selectedRange = NSRange(location: caret ?? (text as NSString).length, length: 0)
  syncPanel(items)
  precondition(panel.showing == showing, "Expected showing=\(showing) for \(text.debugDescription), got \(panel.showing)")
  if showing {
    precondition(panel.rows(for: .root).map(\.path) == paths, "Unexpected rows for \(text.debugDescription): \(panel.rows(for: .root).map(\.path))")
  }
}
panel.onChange = { syncPanel() }

// Whole-prompt `/` lists shortcuts before commands; `@cmd:` lists ONLY commands; inline `/` lists ONLY shortcuts.
expectPanel("/", showing: true, paths: ["shortcut-review", "shortcut-ask", "shortcut-check", "compact"])
expectPanel("@cmd:", showing: true, paths: ["compact"])
expectPanel("hello /", showing: true, paths: ["shortcut-review", "shortcut-ask", "shortcut-check"])
expectPanel("/ world", at: 1, showing: true, paths: ["shortcut-review", "shortcut-ask", "shortcut-check"])
expectPanel("hello /rev world", at: 10, showing: true, paths: ["shortcut-review"])
expectPanel("hello /compact", showing: false)
precondition(input.autocorrectionType == .default)
expectPanel("read /tmp", showing: false)
precondition(input.autocorrectionType == .default)
expectPanel("hello /", items: [compactCommand, fileItem], showing: false)
expectPanel("Check https://example.com/", showing: false)

// Jumping from a pushed `@` category to mid-text `/rev` pops back to root.
expectPanel("@", showing: true, paths: ["file", "skill", "role", "shortcut", "cmd"])
panel.choose(ChatMentionItem(path: "file", name: "Files", kind: "category", subtitle: ""))
expectPanel("hello /rev", showing: true, paths: ["shortcut-review"])
print("PASS: panel visibility, typed scope separation (@cmd: vs / vs inline /), and stack reset")

func makeShortcut(_ id: String, _ slug: String, _ prompt: String, _ mentions: [RuntimeContract.PromptShortcutMention] = []) -> RuntimeContract.PromptShortcut {
  RuntimeContract.PromptShortcut(
    v: 1, id: id, workspaceId: "ws-1", ownerUserId: "user-1", visibility: .private,
    name: slug, emoji: nil, slug: slug, description: nil, scope: .init(),
    revision: "rev-1", createdAt: 1, updatedAt: 1, prompt: prompt, mentions: mentions
  )
}
var bodies: [String: RuntimeContract.PromptShortcut] = [
  "shortcut-review": makeShortcut("shortcut-review", "review", "Review the diff"),
  "shortcut-ask": makeShortcut("shortcut-ask", "ask", "Ask @Reviewer about @src/app.ts\nCarefully", [
    .init(start: 4, end: 13, label: "@Reviewer", target: .agentRole(.init(agentRoleId: "role-reviewer"))),
    .init(start: 20, end: 31, label: "@src/app.ts", target: .file(.init(project: .github(.init(repository: "LodyAI/Lody")), path: "src/app.ts"))),
  ]),
  "shortcut-check": makeShortcut("shortcut-check", "check", "Inspect @src/app.ts", [
    .init(start: 8, end: 19, label: "@src/app.ts", target: .file(.init(project: .github(.init(repository: "LodyAI/Lody")), path: "src/app.ts"))),
  ]),
]
panel.loadShortcut = { id in
  guard let body = bodies[id] else { throw CocoaError(.fileNoSuchFile) }
  return body
}

// Mid-text with space: single space, caret before trailing text, subsequent typing lands at caret.
expectPanel("hello /rev world", at: 10, showing: true, paths: ["shortcut-review"])
panel.choose(reviewShortcut)
waitUntil { input.text == "hello Review the diff world" }
precondition(
  input.text == "hello Review the diff world" && input.selectedRange == NSRange(location: 22, length: 0) && !panel.showing,
  "Mid-text replace failed: text=\(input.text.debugDescription) sel=\(input.selectedRange) showing=\(panel.showing) window=\(panel.window != nil) firstResponder=\(input.isFirstResponder)"
)
input.insertText("now ")
precondition(input.text == "hello Review the diff now world")

// Mid-text without space + multiline emoji/CJK with Chinese `、`.
expectPanel("hello /revworld", at: 10, showing: true, paths: ["shortcut-review"])
panel.choose(reviewShortcut)
waitUntil { input.text == "hello Review the diff world" }
precondition(input.text == "hello Review the diff world" && input.selectedRange == NSRange(location: 22, length: 0))

// `第一行\n` (4) + `请帮我 ` (4) + `😀` (2) + ` ` (1) + `、rev` (4) = 15.
expectPanel("第一行\n请帮我 😀 、rev 一下", at: 15, showing: true, paths: ["shortcut-review"])
panel.choose(reviewShortcut)
waitUntil { input.text == "第一行\n请帮我 😀 Review the diff 一下" }
precondition(input.text == "第一行\n请帮我 😀 Review the diff 一下" && input.selectedRange == NSRange(location: 27, length: 0))

// Rich shortcut (Agent Role + file chip + newline) after an existing chip.
input.text = ""
input.insertReference("@src/first.ts", replacing: NSRange(location: 0, length: 0))
input.insertText("/ask after")
input.selectedRange = NSRange(location: 18, length: 0)
syncPanel()
panel.choose(askShortcut)
waitUntil { input.text.contains("Carefully") }
precondition(input.text == "@src/first.ts Ask 🧪 Reviewer about @src/app.ts\nCarefully after")
precondition(input.markdown == "@src/first.ts Ask @role:role-reviewer about @src/app.ts\nCarefully after")
precondition(input.referenceTokens == ["@src/first.ts", "🧪 Reviewer", "@src/app.ts"] && !panel.showing)

// Chip-ending shortcut must not reopen `@` panel.
expectPanel("before /che after", at: 11, showing: true, paths: ["shortcut-check"])
panel.choose(checkShortcut)
waitUntil { input.text == "before Inspect @src/app.ts after" }
precondition(input.text == "before Inspect @src/app.ts after" && input.selectedRange == NSRange(location: 27, length: 0) && !panel.showing)

// Failed body read falls back to `/shortcut:<slug>` chip mid-text.
bodies.removeValue(forKey: "shortcut-review")
expectPanel("before /rev after", at: 11, showing: true, paths: ["shortcut-review"])
panel.choose(reviewShortcut)
waitUntil { input.text == "before /shortcut:review after" }
precondition(input.text == "before /shortcut:review after" && input.referenceTokens == ["/shortcut:review"] && input.selectedRange == NSRange(location: 24, length: 0))

// Whole-prompt `、` command and `￥`/`¥` skill aliases commit canonical tokens.
expectPanel("、comp", showing: true, paths: ["compact"])
panel.choose(compactCommand)
precondition(input.text == "/compact " && input.referenceTokens == ["/compact"])
for alias in ["￥", "¥"] {
  expectPanel("请用 \(alias)auth 检查", at: 8, showing: true, paths: ["/skills/auth/SKILL.md"])
  panel.choose(skillItem)
  precondition(input.text == "请用 $auth-review 检查" && input.selectedRange == NSRange(location: 16, length: 0))
}

// Async fencing: focus loss and superseded selection cancel stale shortcut writes.
var resumes: [() -> Void] = []
panel.loadShortcut = { id in
  await withCheckedContinuation { c in resumes.append { c.resume() } }
  return makeShortcut(id, id, "BODY-\(id)")
}
expectPanel("before /rev after", at: 11, showing: true, paths: ["shortcut-review"])
panel.choose(reviewShortcut)
waitUntil { resumes.count == 1 }
input.resignFirstResponder()
syncPanel()
resumes[0]()
RunLoop.main.run(until: Date().addingTimeInterval(0.05))
precondition(input.text == "before /rev after", "Focus loss must cancel in-flight shortcut write")

precondition(input.becomeFirstResponder())
expectPanel("before / after", at: 8, showing: true, paths: ["shortcut-review", "shortcut-ask", "shortcut-check"])
panel.choose(reviewShortcut)
waitUntil { resumes.count == 2 }
panel.choose(askShortcut)
waitUntil { resumes.count == 3 }
resumes[1]()
resumes[2]()
waitUntil { input.text == "before BODY-shortcut-ask after" }
precondition(input.text == "before BODY-shortcut-ask after", "Superseded shortcut load must not overwrite newer choice, got \(input.text.debugDescription)")
print("PASS: Lexical mid-text replacement, rich chips, Chinese IME aliases, fallback, and async fencing")

import EditorHistoryPlugin
import Lexical
import LexicalHTML
import LexicalLinkPlugin
import LexicalListPlugin
import LexicalMarkdown
import UIKit

struct ComposerPaste {
  let trial: RichPaste.Trial
  let plainText: String?

  var fileName: String { trial.source == .plain ? ChatAttachment.pastedTextName : "Text.md" }
  var fileText: String { trial.source == .plain ? plainText ?? trial.markdown : trial.markdown }
}

// The editor is only touched on the main actor; the trial runs on a headless peer.
private final class ComposerPasteJob: @unchecked Sendable {
  let editor: Editor
  let providers: [NSItemProvider]

  init(editor: Editor, providers: [NSItemProvider]) {
    self.editor = editor
    self.providers = providers
  }
}

final class ChatComposerInput: TextView {
  var onPasteItems: (([NSItemProvider]) -> Bool)?
  var onPasteLongText: ((ComposerPaste) -> Bool)?

  static func makeEditorView() -> LexicalView {
    let theme = Theme()
    theme.root = [.font: UIFont.dynamic(of: 17), .foregroundColor: UIColor.label]
    theme.setValue(.text, forSubtype: TextNodeThemeSubtype.code, value: [.fontFamily: "Menlo", .backgroundColor: UIColor.tertiarySystemFill])
    theme.code = [
      .fontFamily: "Menlo", .paddingHead: 8.0, .paddingTail: -8.0,
      .codeBlockCustomDrawing: CodeBlockCustomDrawingAttributes(background: .secondarySystemFill, border: .separator, borderWidth: 0.5),
    ]
    theme.quote = [
      .paddingHead: 12.0,
      .quoteCustomDrawing: QuoteCustomDrawingAttributes(barColor: .separator, barWidth: 3, rounded: true, barInsets: .zero),
    ]
    setHeadingFont(of: theme, body: UIFont.dynamic(of: 17))
    let history = EditorHistoryPlugin()
    let config = EditorConfig(theme: theme, plugins: [ListPlugin(), LinkPlugin(), MarkdownShortcutPlugin(), history])
    let view = LexicalView(editorConfig: config, featureFlags: FeatureFlags(), textViewType: ChatComposerInput.self)
    try? view.editor.registerNode(nodeType: .lodyReference, class: ChatReferenceNode.self)
    (view.textView as? ChatComposerInput)?.history = history
    return view
  }

  // Matches ChatMarkdownTheme's title font, which the transcript uses for every heading level.
  private static func setHeadingFont(of theme: Theme, body: UIFont) {
    let font = UIFont.systemFont(ofSize: body.pointSize * 20 / 17, weight: .semibold)
    for tag in ["h1", "h2", "h3", "h4", "h5", "h6"] {
      theme.setValue(.heading, forSubtype: tag, value: [.font: font])
    }
  }

  private var history: EditorHistoryPlugin? {
    didSet {
      guard let undoManager = history?.undoManager else { return }
      for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
        NotificationCenter.default.addObserver(self, selector: #selector(historyDidChange), name: name, object: undoManager)
      }
    }
  }

  override var undoManager: UndoManager? {
    history?.undoManager ?? super.undoManager
  }

  @objc private func historyDidChange() {
    delegate?.textViewDidChange?(self)
  }

  override var font: UIFont? {
    didSet {
      guard let font, (editor.getTheme().root?[.font] as? UIFont) != font else { return }
      editor.getTheme().root?[.font] = font
      Self.setHeadingFont(of: editor.getTheme(), body: font)
      try? editor.update { editor.dirtyType = .fullReconcile }
    }
  }

  /// A reference chip's label to the token the agent receives, for chips that show something
  /// friendlier than their token (an Agent Role reads "🧪 Reviewer" but sends `@role:<id>`).
  private(set) var labelledReferences: [String: String] = [:]

  /// The text sent: each labelled chip's token restored in place, chip by chip in order.
  var markdown: String {
    let legacy = labelledReferences
    let exporter = MarkdownExporter(transformers: [.textMatch { node, _, _ in
      guard let reference = node as? ChatReferenceNode else { return nil }
      return reference.referenceToken ?? legacy[reference.getTextContent()] ?? reference.getTextContent()
    }] + MarkdownExporter.gfm.transformers, escapesText: false, preservesNewlines: true)
    return (try? exporter.export(editor)) ?? (text ?? "")
  }

  /// The labels of the chips in the editor, in document order.
  private var referenceLabels: [String] {
    var labels: [String] = []
    try? editor.read {
      func collect(_ node: Node) {
        if let reference = node as? ChatReferenceNode { labels.append(reference.getTextContent()) }
        (node as? ElementNode)?.getChildren().forEach(collect)
      }
      getRoot().map(collect)
    }
    return labels
  }

  func hydrateReferences(_ items: [ChatMentionItem]) {
    let labels = Dictionary(items.filter { $0.kind == "session" || $0.kind == "role" }.map { item in
      (item.insertText ?? "@" + item.path, item.kind == "session" ? "@" + item.name : ChatRoleLabel(emoji: item.emoji, name: item.name).text)
    }, uniquingKeysWith: { first, _ in first })
    let legacy = labelledReferences
    var needsUpdate = false
    try? editor.read {
      func inspect(_ node: Node) {
        if let reference = node as? ChatReferenceNode {
          let token = reference.referenceToken ?? legacy[reference.getTextContent()] ?? reference.getTextContent()
          if let label = labels[token], label != reference.getTextContent() { needsUpdate = true }
        }
        (node as? ElementNode)?.getChildren().forEach(inspect)
      }
      getRoot().map(inspect)
    }
    guard needsUpdate else { return }
    try? editor.update {
      func visit(_ node: Node) throws {
        if let reference = node as? ChatReferenceNode {
          let token = reference.referenceToken ?? legacy[reference.getTextContent()] ?? reference.getTextContent()
          if let label = labels[token], label != reference.getTextContent() {
            let writable: ChatReferenceNode = try reference.getWritable()
            writable.referenceToken = token
            try writable.setText(label)
          }
        }
        for child in (node as? ElementNode)?.getChildren() ?? [] { try visit(child) }
      }
      if let root = getRoot() { try visit(root) }
    }
  }

  var serializedState: String? {
    text.isEmpty ? nil : try? editor.getEditorState().toJSON()
  }

  // Drafts persist the editor state; anything else is plain text from an older build.
  var draftEnvelope: String {
    guard let state = serializedState, let json = try? JSONSerialization.jsonObject(with: Data(state.utf8)) else { return text ?? "" }
    var envelope: [String: Any] = ["v": 1, "lexical": json]
    // Labelled chips keep their tokens across restores.
    if !labelledReferences.isEmpty { envelope["references"] = labelledReferences }
    guard let data = try? JSONSerialization.data(withJSONObject: envelope), let value = String(data: data, encoding: .utf8) else { return text ?? "" }
    return value
  }

  func restoreDraft(_ stored: String) {
    if let data = stored.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      object["v"] as? Int == 1, let lexical = object["lexical"], let state = try? JSONSerialization.data(withJSONObject: lexical),
      let json = String(data: state, encoding: .utf8), restore(state: json) {
      labelledReferences = (object["references"] as? [String: String]) ?? [:]
      return
    }
    text = stored
  }

  @discardableResult
  func restore(state json: String) -> Bool {
    guard let state = try? EditorState.fromJSON(json: json, editor: editor), (try? editor.setEditorState(state)) != nil else { return false }
    try? editor.update { _ = try getRoot()?.selectEnd() }
    return true
  }

  func appendParagraphs(_ value: String) {
    guard !text.isEmpty else {
      text = value
      return
    }
    try? editor.update {
      guard let root = getRoot() else { return }
      var last: ParagraphNode?
      for line in [""] + value.components(separatedBy: "\n") {
        let paragraph = createParagraphNode()
        if !line.isEmpty { try paragraph.append([createTextNode(text: line)]) }
        try root.append([paragraph])
        last = paragraph
      }
      _ = try last?.selectEnd()
    }
  }

  /// Inserts a reference chip over `range`. With a `label` the chip shows it and sends `token`.
  @discardableResult
  func insertReference(_ token: String, label: String? = nil, replacing range: NSRange) -> Bool {
    insertSegments([ChatComposerSegment(text: label ?? token, token: label == nil ? nil : token, reference: true)], replacing: range)
  }

  /// Inserts text and reference chips over `range` via `ChatComposerReplacement.plan`.
  /// Returns `false` without mutating the editor if `range` is out of bounds or exceeds the prompt limit.
  @discardableResult
  func insertSegments(_ segments: [ChatComposerSegment], replacing range: NSRange) -> Bool {
    guard let plan = ChatComposerReplacement.plan(segments: segments, in: text ?? "", replacing: range) else {
      return false
    }
    selectedRange = plan.range
    for segment in plan.segments where segment.reference {
      if let token = segment.token, token != segment.text { labelledReferences[segment.text] = token }
    }
    try? editor.update {
      guard let selection = try getSelection() as? RangeSelection else { return }
      var nodes: [Node] = []
      for segment in plan.segments where !segment.text.isEmpty {
        if segment.reference {
          let node = ChatReferenceNode(text: segment.text, key: nil)
          node.referenceToken = segment.token ?? segment.text
          nodes.append(node)
          continue
        }
        // A body's newlines become line breaks.
        let lines = segment.text.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
          if index > 0 { nodes.append(createLineBreakNode()) }
          if !line.isEmpty { nodes.append(createTextNode(text: line)) }
        }
      }
      if plan.appendTrailingSpace { nodes.append(createTextNode(text: " ")) }
      _ = try selection.insertNodes(nodes: nodes, selectStart: false)
    }
    delegate?.textViewDidChange?(self)
    return true
  }

  var referenceTokens: [String] {
    var tokens: [String] = []
    try? editor.read {
      func collect(_ node: Node) {
        if let reference = node as? ChatReferenceNode { tokens.append(reference.getTextContent()) }
        (node as? ElementNode)?.getChildren().forEach(collect)
      }
      getRoot().map(collect)
    }
    return tokens
  }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(pastePlainText(_:)) { return isEditable && UIPasteboard.general.hasStrings }
    if action == #selector(paste(_:)), isEditable, UIPasteboard.general.numberOfItems > 0 { return true }
    return super.canPerformAction(action, withSender: sender)
  }

  override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
    ChatAttachment.canPaste(itemProviders) || super.canPaste(itemProviders)
  }

  override func paste(itemProviders: [NSItemProvider]) {
    pasteContent(itemProviders, plainTextOnly: false)
  }

  override func paste(_ sender: Any?) {
    pasteContent(UIPasteboard.general.itemProviders, plainTextOnly: false)
  }

  @objc func pastePlainText(_ sender: Any?) {
    pastePlainText(from: UIPasteboard.general.itemProviders)
  }

  func pastePlainText(from providers: [NSItemProvider]) {
    pasteContent(providers, plainTextOnly: true)
  }

  private func pasteContent(_ providers: [NSItemProvider], plainTextOnly: Bool) {
    guard isEditable else { return }
    if !plainTextOnly, onPasteItems?(providers) == true { return }
    unmarkText()
    let job = ComposerPasteJob(editor: editor, providers: providers)
    let plain = plainTextOnly || ((try? RichPaste.gfm.prefersPlainText(in: editor)) ?? false)
    Task { @MainActor [weak self] in
      let sources = await PasteboardReader.sources(job.providers, plainTextOnly: plain)
      let trial = await Task.detached { try? RichPaste.gfm.trial(sources, for: job.editor) }.value
      guard let self, self.isEditable else { return }
      guard let trial else {
        if !plainTextOnly && sources.isEmpty { self.pasteProviders(providers) }
        return
      }
      let paste = ComposerPaste(trial: trial, plainText: sources.first { $0.kind == .plain }?.text)
      if !plainTextOnly, ChatAttachment.shouldPromotePastedText(trial.markdown), self.onPasteLongText?(paste) == true { return }
      self.insertPaste(paste)
    }
  }

  @discardableResult
  func insertPaste(_ paste: ComposerPaste, at location: Int? = nil) -> Bool {
    if let location { selectedRange = NSRange(location: min(location, (text as NSString).length), length: 0) }
    guard delegate?.textView?(self, shouldChangeTextIn: selectedRange, replacementText: paste.trial.markdown) != false,
      (try? RichPaste.gfm.insert(paste.trial, into: editor)) != nil
    else { return false }
    delegate?.textViewDidChange?(self)
    return true
  }

  private func pasteProviders(_ providers: [NSItemProvider]) {
    super.paste(itemProviders: providers)
  }
}

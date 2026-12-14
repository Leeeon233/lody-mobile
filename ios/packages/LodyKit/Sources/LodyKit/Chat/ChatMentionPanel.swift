import ChatKit
import LodyCore
import UIKit

/// Closed set of mention categories shown in the panel (prompt shortcuts split out of `cmd`).
enum ChatMentionCategory: String, CaseIterable, Hashable, Sendable {
  case file, skill, session, role, issue, pr, shortcut, cmd

  var localizationKey: String {
    switch self {
    case .file: "files"
    case .skill: "skills"
    case .session: "sessions"
    case .role: "roles"
    case .issue: "issues"
    case .pr: "prs"
    case .shortcut: "shortcuts"
    case .cmd: "commands"
    }
  }

  var title: String {
    String(localized: String.LocalizationValue("native.chat.mention." + localizationKey), bundle: .lody)
  }

  var glyph: String {
    switch self {
    case .file: "doc.text"
    case .skill: "sparkles"
    case .session: "bubble.left.and.bubble.right"
    case .role: "person.crop.rectangle"
    case .issue: "exclamationmark.circle"
    case .pr: "arrow.triangle.branch"
    case .shortcut: "bolt"
    case .cmd: "command"
    }
  }
}

/// Active trigger scope. Separates whole-prompt `/` (shortcuts + agent commands) from
/// `@cmd:` (agent commands only) and inline `/` (prompt shortcuts only) by type.
enum ChatMentionScope: Equatable, Hashable, Sendable {
  case all
  case slashWholePrompt
  case category(ChatMentionCategory)

  func includes(_ category: ChatMentionCategory) -> Bool {
    switch self {
    case .all: true
    case .slashWholePrompt: category == .shortcut || category == .cmd
    case .category(let target): category == target
    }
  }
}

struct ChatMentionItem: Decodable, Equatable {
  let path: String
  let name: String
  let kind: String
  let subtitle: String
  var insertText: String?
  /// A Role's emoji: it leads the row instead of a symbol (as the run-config Role row).
  var emoji: String?

  /// Folders browse with the files; prompt shortcuts (the runtime lists them with the agent's
  /// commands, inserting `/shortcut:<slug>`) are their own category, as web's mention menu.
  var mentionCategory: ChatMentionCategory? {
    if kind == "directory" { return .file }
    if kind == "cmd", (insertText ?? "").hasPrefix("/shortcut:") { return .shortcut }
    return ChatMentionCategory(rawValue: kind)
  }

  /// Chip segment inserted when this item is committed directly.
  var chipSegment: ChatComposerSegment {
    let token = insertText ?? ("@" + path)
    if kind == "role" {
      return ChatComposerSegment(text: ChatRoleLabel(emoji: emoji, name: name).text, token: token, reference: true)
    }
    if kind == "session" {
      return ChatComposerSegment(text: "@" + name, token: token, reference: true)
    }
    return ChatComposerSegment(text: token, reference: true)
  }

  static let categories = ChatMentionCategory.allCases.map(\.rawValue)
  static let labels = Dictionary(uniqueKeysWithValues: ChatMentionCategory.allCases.map { ($0.rawValue, $0.localizationKey) })

  /// An emoji as a list image (drawn in its own colours, never tinted).
  static func emojiImage(_ emoji: String, size: CGFloat) -> UIImage {
    let font = UIFont.systemFont(ofSize: size * 0.85)
    let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
      let text = emoji as NSString
      let bounds = text.size(withAttributes: [.font: font])
      text.draw(at: CGPoint(x: (size - bounds.width) / 2, y: (size - bounds.height) / 2), withAttributes: [.font: font])
    }
    return image.withRenderingMode(.alwaysOriginal)
  }

  func matches(_ query: String) -> Bool {
    query.isEmpty || (name + " " + path + " " + subtitle).localizedStandardContains(query)
  }

  private var glyphName: String {
    if kind == "category" { return ChatMentionCategory(rawValue: path)?.glyph ?? "folder" }
    if kind == "directory" { return "folder" }
    return mentionCategory?.glyph ?? "doc.text"
  }

  var content: UIListContentConfiguration {
    var content = UIListContentConfiguration.subtitleCell()
    content.text = name
    content.secondaryText = subtitle
    content.textProperties.font = .dynamic(of: 16, weight: .medium)
    content.secondaryTextProperties.font = .dynamic(of: 13)
    content.secondaryTextProperties.color = .secondaryLabel
    content.secondaryTextProperties.numberOfLines = 1
    content.image = UIImage(systemName: glyphName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular))
    if kind == "role" {
      content.image = Self.emojiImage(ChatRoleLabel(emoji: emoji, name: name).emoji, size: 20)
    }
    content.imageProperties.tintColor = .secondaryLabel
    content.imageProperties.maximumSize = CGSize(width: 20, height: 20)
    content.imageProperties.reservedLayoutSize = CGSize(width: 32, height: 32)
    content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14)
    return content
  }
}

/// One level of the mention panel: the categories (or typed matches), one category, or a folder.
enum ChatMentionLevel: Hashable {
  case root
  case category(ChatMentionCategory)
  case directory(String)
}

/// Notion-style mention panel, docked between the prompt and the keyboard: the prompt stays
/// above it and keeps focus (typing after the trigger filters the visible level), and choosing a
/// category or folder pushes the next level on a native navigation stack.
final class ChatMentionPanel: UIView {
  /// The panel's height while shown; the keyboard sits right below it.
  static let dockHeight: CGFloat = 280
  private let navigation = UINavigationController()
  private let root: ChatMentionLevelController
  private var catalog: [ChatMentionItem] = []
  private(set) var activeTrigger: ActiveTrigger?
  var query: String { activeTrigger?.query ?? "" }
  private var applyingEdit = false
  private var dismissedText: String?
  private weak var input: UITextView?
  private(set) var showing = false
  var onChange: (() -> Void)?
  /// Kept for hosts that still route a category to a page; the docked panel never asks.
  var onBrowse: (([String: String]) -> Void)?
  /// Reads a prompt shortcut's body by id, so choosing one writes the body (web); without it, or
  /// when the read fails, the `/shortcut:<slug>` token goes in and the runtime expands it at send.
  var loadShortcut: ((String) async throws -> RuntimeContract.PromptShortcut)?
  private var shortcutLoad: Task<Void, Never>?
  private(set) var panelHeight: CGFloat = 0

  override init(frame: CGRect) {
    root = ChatMentionLevelController(level: .root)
    super.init(frame: frame)
    accessibilityIdentifier = "mention-panel"
    isHidden = true
    alpha = 0
    backgroundColor = .systemBackground
    layer.cornerRadius = 20
    layer.cornerCurve = .continuous
    layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    clipsToBounds = true
    root.panel = self
    navigation.setViewControllers([root], animated: false)
    navigation.view.backgroundColor = .clear
    // Levels draw their own compact header; the system bar never shows.
    navigation.setNavigationBarHidden(true, animated: false)
    // A hidden bar would otherwise disable the edge swipe back between levels.
    navigation.interactivePopGestureRecognizer?.delegate = nil
    let separator = UIView()
    separator.backgroundColor = .separator
    separator.isUserInteractionEnabled = false
    for view in [navigation.view!, separator] {
      addSubview(view)
      view.translatesAutoresizingMaskIntoConstraints = false
    }
    NSLayoutConstraint.activate([
      navigation.view.topAnchor.constraint(equalTo: topAnchor),
      navigation.view.bottomAnchor.constraint(equalTo: bottomAnchor),
      navigation.view.leadingAnchor.constraint(equalTo: leadingAnchor),
      navigation.view.trailingAnchor.constraint(equalTo: trailingAnchor),
      separator.topAnchor.constraint(equalTo: topAnchor),
      separator.leadingAnchor.constraint(equalTo: leadingAnchor),
      separator.trailingAnchor.constraint(equalTo: trailingAnchor),
      separator.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      navigation.willMove(toParent: nil)
      navigation.removeFromParent()
      reset(animated: false)
      return
    }
    // Proper containment so the stack gets appearance callbacks and its push transitions.
    var responder: UIResponder? = next
    while let current = responder {
      if let controller = current as? UIViewController {
        if navigation.parent !== controller {
          navigation.willMove(toParent: nil)
          navigation.removeFromParent()
          controller.addChild(navigation)
          navigation.didMove(toParent: controller)
        }
        break
      }
      responder = current.next
    }
  }

  struct ActiveTrigger: Equatable {
    let range: NSRange
    let query: String
    let scope: ChatMentionScope
  }

  /// Resolves the active trigger at a collapsed UTF-16 `selection`:
  /// - `@` (and `@<ns>:`), `$` / `￥` / `¥` (skills), and `/` / `、` require text start or preceding whitespace.
  /// - `/` or `、` owning the whole prompt (`range == 0..<length`) scopes to `.slashWholePrompt` (shortcuts + commands);
  ///   with any surrounding text it scopes to `.category(.shortcut)`.
  /// - For `/`, any `/` in the contiguous non-whitespace suffix suppresses triggering (POSIX paths like `/tmp/file`).
  static func activeTrigger(text: String, selection: NSRange) -> ActiveTrigger? {
    let ns = text as NSString
    guard selection.length == 0, selection.location > 0, selection.location <= ns.length else { return nil }
    let prefix = ns.substring(to: selection.location)
    guard let token = prefix.range(of: "(?:^|\\s)(?:[@$￥¥][^\\s@$￥¥]*|[/、][^\\s/、]*)$", options: .regularExpression),
          let at = prefix[token].firstIndex(where: { "@$￥¥/、".contains($0) }) else { return nil }
    let triggerChar = prefix[at]
    if triggerChar == "/" {
      let tail = ns.substring(from: selection.location).prefix(while: { !$0.isWhitespace })
      if tail.contains("/") { return nil }
    }
    let range = NSRange(at..<prefix.endIndex, in: prefix)
    var query = String(prefix[prefix.index(after: at)...])
    let scope: ChatMentionScope
    switch triggerChar {
    case "$", "￥", "¥":
      scope = .category(.skill)
    case "/", "、":
      let wholePrompt = range.location == 0 && NSMaxRange(range) == ns.length
      scope = wholePrompt ? .slashWholePrompt : .category(.shortcut)
    default:
      if let colon = query.firstIndex(of: ":"), let category = ChatMentionCategory(rawValue: String(query[..<colon])) {
        scope = .category(category)
        query = String(query[query.index(after: colon)...])
      } else {
        scope = .all
      }
    }
    return ActiveTrigger(range: range, query: query, scope: scope)
  }

  func update(input: UITextView, items: [ChatMentionItem], enabled: Bool = true) {
    guard !applyingEdit else { return }
    self.input = input
    catalog = items
    let previous = activeTrigger
    let text = input.text ?? ""
    let active = enabled ? Self.activeTrigger(text: text, selection: input.selectedRange) : nil
    activeTrigger = active
    if previous != active { shortcutLoad?.cancel() }
    if (previous?.scope != active?.scope || previous?.range.location != active?.range.location) && navigation.viewControllers.count > 1 {
      navigation.popToRootViewController(animated: false)
    }
    // At the root nothing to offer closes the panel; a pushed level shows its own empty state.
    let hasRows = active != nil && (navigation.viewControllers.count > 1 || !rows(for: .root).isEmpty)
    // Disable autocorrection only when the panel actually offers rows, so plain prose is undisturbed.
    let correction: UITextAutocorrectionType = hasRows ? .no : .default
    if input.autocorrectionType != correction {
      input.autocorrectionType = correction
      input.reloadInputViews()
    }
    guard input.isFirstResponder, input.markedTextRange == nil, hasRows, dismissedText != text else {
      reset(animated: true)
      return
    }
    for controller in navigation.viewControllers {
      (controller as? ChatMentionLevelController)?.reload(animated: controller === navigation.topViewController && showing)
    }
    setShowing(true)
  }

  /// The rows one level shows for the current trigger.
  func rows(for level: ChatMentionLevel) -> [ChatMentionItem] {
    let items = catalog.filter { $0.kind != "category" }
    let query = self.query
    let scope = activeTrigger?.scope ?? .all
    switch level {
    case .root:
      guard query.isEmpty && scope == .all else {
        let matches = items.filter { item in
          guard let category = item.mentionCategory else { return false }
          return scope.includes(category) && item.matches(query)
        }
        // Whole-prompt `/` leads with prompt shortcuts, then the agent's commands (web's category order).
        guard scope == .slashWholePrompt else { return matches }
        return matches.filter { $0.mentionCategory == .shortcut } + matches.filter { $0.mentionCategory != .shortcut }
      }
      let provided = catalog.filter { $0.kind == "category" }
      if !provided.isEmpty { return provided }
      return ChatMentionCategory.allCases.filter { category in
        category == .file || category == .skill || items.contains { $0.mentionCategory == category }
      }.map { category in
        ChatMentionItem(path: category.rawValue, name: category.title, kind: "category", subtitle: "")
      }
    case .category(let category):
      let scopedItems = items.filter { $0.mentionCategory == category }
      if category == .file && query.isEmpty { return scopedItems.filter { Self.parent($0.path).isEmpty } }
      return scopedItems.filter { $0.matches(query) }
    case .directory(let path):
      let files = items.filter { $0.mentionCategory == .file }
      if query.isEmpty { return files.filter { Self.parent($0.path) == path } }
      return files.filter { $0.path.hasPrefix(path + "/") && $0.matches(query) }
    }
  }

  private static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }

  /// A row was chosen: categories and folders open their level; anything else is inserted.
  func choose(_ item: ChatMentionItem) {
    if item.kind == "category", let category = ChatMentionCategory(rawValue: item.path) {
      push(.category(category), title: item.name)
    } else if item.kind == "directory" {
      push(.directory(item.path), title: (item.path as NSString).lastPathComponent)
    } else if item.mentionCategory == .shortcut, loadShortcut != nil {
      insertShortcut(item)
    } else {
      insert(item)
    }
  }

  /// A Role's chip: its emoji and name, as the catalog lists it (web).
  private func roleLabel(_ id: String) -> ChatRoleLabel? {
    guard let role = catalog.first(where: { $0.kind == "role" && ($0.path == id || $0.path.hasPrefix(id + "@")) }) else { return nil }
    return ChatRoleLabel(emoji: role.emoji, name: role.name)
  }

  /// Writes the shortcut's body over the trigger once it is read, if focus and prompt are unchanged.
  private func insertShortcut(_ item: ChatMentionItem) {
    guard let input, let trigger = activeTrigger, let load = loadShortcut else { return insert(item) }
    let before = input.text ?? ""
    let beforeSelection = input.selectedRange
    UISelectionFeedbackGenerator().selectionChanged()
    shortcutLoad?.cancel()
    shortcutLoad = Task { @MainActor [weak self, weak input] in
      let body = try? await load(item.path)
      guard let self, let input, !Task.isCancelled,
            self.window != nil, self.input === input, input.isFirstResponder,
            self.activeTrigger == trigger, input.text == before, input.selectedRange == beforeSelection else { return }
      let segments: [ChatComposerSegment]
      if let body, input is ChatComposerInput {
        segments = ChatShortcutInsertion.segments(prompt: body.prompt, mentions: body.mentions) { self.roleLabel($0) }
      } else {
        segments = [item.chipSegment]
      }
      self.commit(segments, into: input, range: trigger.range)
    }
  }

  /// A folder level's own row: reference the folder itself.
  func chooseDirectory(_ path: String) {
    let item = catalog.first { $0.path == path && $0.kind == "directory" }
      ?? ChatMentionItem(path: path, name: (path as NSString).lastPathComponent, kind: "directory", subtitle: "")
    insert(item)
  }

  private func push(_ level: ChatMentionLevel, title: String) {
    let controller = ChatMentionLevelController(level: level)
    controller.panel = self
    controller.title = title
    UISelectionFeedbackGenerator().selectionChanged()
    navigation.pushViewController(controller, animated: !UIAccessibility.isReduceMotionEnabled)
  }

  private func insert(_ item: ChatMentionItem) {
    guard let input, let range = activeTrigger?.range else { return }
    commit([item.chipSegment], into: input, range: range)
  }

  private func setShowing(_ value: Bool, animated: Bool = true) {
    let height = value ? Self.dockHeight : 0
    let changed = showing != value || panelHeight != height
    showing = value
    panelHeight = height
    if value { isHidden = false }
    guard changed else { return }
    let apply = { self.alpha = value ? 1 : 0 }
    if animated && window != nil && !UIAccessibility.isReduceMotionEnabled {
      UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .curveEaseOut], animations: apply) { _ in
        if !self.showing { self.isHidden = true }
      }
    } else {
      apply()
      isHidden = !value
    }
  }

  /// Hide, cancel any in-flight shortcut read, and return to the categories.
  private func reset(animated: Bool) {
    shortcutLoad?.cancel()
    setShowing(false, animated: animated)
    if navigation.viewControllers.count > 1 { navigation.popToRootViewController(animated: false) }
  }

  func open(input: UITextView) {
    dismissedText = nil
    input.becomeFirstResponder()
    if Self.activeTrigger(text: input.text ?? "", selection: input.selectedRange) == nil {
      let text = (input.text ?? "") as NSString
      let caret = input.selectedRange.location
      var prefix = ""
      if caret > 0 && text.substring(to: caret).last?.isWhitespace == false { prefix = " " }
      input.insertText(prefix + "@")
    }
    onChange?()
  }

  func finishBrowse(path: String?, selectedItem: ChatMentionItem? = nil) {
    guard let input, let range = activeTrigger?.range else { return }
    if let path, let item = selectedItem ?? catalog.first(where: { $0.path == path }), item.path == path {
      commit([item.chipSegment], into: input, range: range)
    } else {
      dismissedText = input.text
      onChange?()
    }
  }

  private func commit(_ segments: [ChatComposerSegment], into input: UITextView, range: NSRange) {
    shortcutLoad?.cancel()
    if let composer = input as? ChatComposerInput {
      applyingEdit = true
      let inserted = composer.insertSegments(segments, replacing: range)
      applyingEdit = false
      guard inserted else { return }
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      onChange?()
      return
    }
    guard let plan = ChatComposerReplacement.plan(segments: segments, in: input.text ?? "", replacing: range) else { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    applyingEdit = true
    input.selectedRange = plan.range
    input.insertText(plan.plainText)
    applyingEdit = false
    if segments.count == 1, segments[0].reference {
      input.textStorage.addAttribute(.foregroundColor, value: UIColor.lodyAccent, range: NSRange(location: plan.range.location, length: (segments[0].text as NSString).length))
      input.typingAttributes[.foregroundColor] = UIColor.label
    }
    onChange?()
  }
}

/// One level of the panel: a native list (diffable data source) on the panel's navigation stack.
/// Rows never take focus, so the prompt keeps the keyboard while the reader moves through levels.
final class ChatMentionLevelController: UIViewController, UICollectionViewDelegate {
  let level: ChatMentionLevel
  weak var panel: ChatMentionPanel?
  private var list: UICollectionView!
  private var data: UICollectionViewDiffableDataSource<Int, String>!
  private var rows: [String: ChatMentionItem] = [:]
  private static let folderRow = "\u{0}folder"

  init(level: ChatMentionLevel) {
    self.level = level
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    // Opaque, so the level being covered never shows through during the push.
    view.backgroundColor = .systemBackground
    edgesForExtendedLayout = []
    var config = UICollectionLayoutListConfiguration(appearance: .plain)
    config.backgroundColor = .clear
    config.showsSeparators = true
    list = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout.list(using: config))
    list.translatesAutoresizingMaskIntoConstraints = false
    list.backgroundColor = .clear
    list.keyboardDismissMode = .none
    list.contentInsetAdjustmentBehavior = .never
    list.delegate = self
    list.accessibilityIdentifier = "mention-list"
    view.addSubview(list)
    // The system bar is much too tall for a 280 pt panel; deeper levels get a compact header
    // (back chevron + title) and the stack keeps its native push / pop transitions.
    let header = level == .root ? nil : makeHeader()
    NSLayoutConstraint.activate([
      list.topAnchor.constraint(equalTo: header?.bottomAnchor ?? view.topAnchor),
      list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
    let registration = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
      guard let self else { return }
      if id == Self.folderRow, case .directory(let path) = self.level {
        var content = UIListContentConfiguration.cell()
        content.text = String.localizedStringWithFormat(
          String(localized: "native.chat.mention.directory", bundle: .lody), (path as NSString).lastPathComponent)
        content.textProperties.color = .lodyAccent
        content.textProperties.font = .dynamic(of: 16, weight: .medium)
        content.image = UIImage(systemName: "folder.badge.plus")
        content.imageProperties.tintColor = .lodyAccent
        content.imageProperties.reservedLayoutSize = CGSize(width: 32, height: 32)
        cell.contentConfiguration = content
        cell.accessories = []
        cell.accessibilityIdentifier = "mention-use-directory"
        return
      }
      guard let item = self.rows[id] else { return }
      cell.contentConfiguration = Self.content(item)
      cell.accessibilityIdentifier = "mention-item:" + item.path
      cell.accessories = item.kind == "category" || item.kind == "directory" ? [.disclosureIndicator()] : []
    }
    data = UICollectionViewDiffableDataSource(collectionView: list) { collection, indexPath, id in
      collection.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
    }
    reload(animated: false)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setNavigationBarHidden(true, animated: false)
    if isViewLoaded { reload(animated: false) }
  }

  /// 44 pt (the minimum touch target, still far shorter than the system bar): a plain back
  /// chevron, the level's title, and a hairline under them.
  private func makeHeader() -> UIView {
    let header = UIView()
    header.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(header)
    let back = UIButton(type: .system)
    var config = UIButton.Configuration.plain()
    config.image = UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
    config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8)
    back.configuration = config
    back.tintColor = .label
    back.accessibilityLabel = String(localized: "native.chat.mention.back", bundle: .lody)
    back.accessibilityIdentifier = "mention-back"
    back.addAction(UIAction { [weak self] _ in self?.navigationController?.popViewController(animated: true) }, for: .touchUpInside)
    let label = UILabel()
    label.text = title
    label.font = .dynamic(of: 15, weight: .semibold)
    label.textColor = .label
    label.lineBreakMode = .byTruncatingMiddle
    label.accessibilityTraits = .header
    let line = UIView()
    line.backgroundColor = .separator
    for child in [back, label, line] {
      child.translatesAutoresizingMaskIntoConstraints = false
      header.addSubview(child)
    }
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: view.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      header.heightAnchor.constraint(equalToConstant: 44),
      back.leadingAnchor.constraint(equalTo: header.leadingAnchor),
      back.topAnchor.constraint(equalTo: header.topAnchor),
      back.bottomAnchor.constraint(equalTo: header.bottomAnchor),
      back.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
      label.leadingAnchor.constraint(equalTo: back.trailingAnchor),
      label.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -16),
      label.centerYAnchor.constraint(equalTo: header.centerYAnchor),
      line.leadingAnchor.constraint(equalTo: header.leadingAnchor),
      line.trailingAnchor.constraint(equalTo: header.trailingAnchor),
      line.bottomAnchor.constraint(equalTo: header.bottomAnchor),
      line.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
    ])
    return header
  }

  func reload(animated: Bool) {
    guard isViewLoaded, let panel else { return }
    let items = panel.rows(for: level)
    rows = Dictionary(items.map { ($0.path + "\n" + $0.kind, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set<String>()
    // Diffable identifiers must be unique; the catalog can repeat a path.
    var ids = items.map { $0.path + "\n" + $0.kind }.filter { seen.insert($0).inserted }
    if case .directory = level, panel.query.isEmpty { ids.insert(Self.folderRow, at: 0) }
    var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
    snapshot.appendSections([0])
    snapshot.appendItems(ids)
    snapshot.reconfigureItems(ids)
    data.apply(snapshot, animatingDifferences: animated)
    if ids.isEmpty {
      var empty = UIContentUnavailableConfiguration.empty()
      empty.text = String(localized: "native.chat.mention.empty", bundle: .lody)
      empty.textProperties.font = .dynamic(of: 15)
      empty.textProperties.color = .secondaryLabel
      contentUnavailableConfiguration = empty
    } else {
      contentUnavailableConfiguration = nil
    }
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    collectionView.deselectItem(at: indexPath, animated: true)
    guard let id = data.itemIdentifier(for: indexPath), let panel else { return }
    if id == Self.folderRow, case .directory(let path) = level { return panel.chooseDirectory(path) }
    if let item = rows[id] { panel.choose(item) }
  }

  private static func content(_ item: ChatMentionItem) -> UIListContentConfiguration {
    var content = item.content
    if item.kind == "category" {
      content.secondaryText = item.subtitle.isEmpty ? nil : item.subtitle
      content.textProperties.font = .dynamic(of: 16)
      let glyph = ChatMentionCategory(rawValue: item.path)?.glyph ?? "folder"
      content.image = UIImage(systemName: glyph, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular))
      content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
    } else {
      if item.kind == "file" || item.kind == "directory" { content.text = (item.path as NSString).lastPathComponent }
      if item.kind == "skill" || item.kind == "cmd" { content.text = item.insertText ?? item.name }
    }
    return content
  }
}

/// Exercise the production SessionScreen/CreateSessionScreen wiring without a cloud account.
@MainActor enum MentionFixture {
  private static var creationSequence = 0
  static func response(_ payload: String, options: Bool = false) -> String? {
    guard LodyUIVerify.mentions,
          let data = payload.data(using: .utf8),
          let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          args["workspaceId"] as? String == "ui-home" else { return nil }
    if options {
      creationSequence += 1
      let sessionId = "ui-new-\(creationSequence)"
      if (args["projectId"] as? String)?.hasPrefix("github:") == true {
        return ##"{"sessionId":"\##(sessionId)","agents":[{"id":"fixture","name":"Fixture Agent","machineId":"ui","machineName":"Fixture Mac","cliType":"builtin","agentType":"codex"},{"id":"shared-agent","name":"Teammate Agent","machineId":"shared","machineName":"Teammate Mac","cliType":"builtin","agentType":"codex"}],"capabilities":[]}"##
      }
      return ##"{"sessionId":"\##(sessionId)","agents":[{"id":"fixture","name":"Fixture Agent","machineId":"ui","machineName":"Fixture Mac","cliType":"builtin","agentType":"codex"}],"capabilities":[]}"##
    }
    switch args["category"] as? String {
    case "skill":
      return ##"{"items":[{"path":"/fixture/skills/auth/SKILL.md","name":"auth-review","kind":"skill","subtitle":"Review authentication","insertText":"$auth-review"}],"truncated":false,"incomplete":false}"##
    case "session":
      return ##"{"items":[{"path":"ui-review","name":"Review authentication","kind":"session","subtitle":"Lody iOS","insertText":"@session:ui-review"},{"path":"ui-followup","name":"Follow up","kind":"session","subtitle":"Lody iOS","insertText":"@session:ui-followup"}],"truncated":false,"incomplete":false}"##
    case "role":
      return ##"{"items":[{"path":"role-reviewer","name":"Reviewer","kind":"role","subtitle":"Review changes and report regressions","insertText":"@role:role-reviewer"}],"truncated":false,"incomplete":false}"##
    case "issue":
      return ##"{"items":[{"path":"issue:11","name":"Mentions alignment","kind":"issue","subtitle":"LodyAI/Lody #11","insertText":"#11"}],"truncated":false,"incomplete":false}"##
    case "pr":
      return ##"{"items":[{"path":"pr:12","name":"Review implementation","kind":"pr","subtitle":"LodyAI/Lody #12","insertText":"#12"}],"truncated":false,"incomplete":false}"##
    case "cmd":
      return ##"{"items":[{"path":"compact","name":"compact","kind":"cmd","subtitle":"Compact this conversation","insertText":"/compact"}],"truncated":false,"incomplete":false}"##
    case "file":
      return ##"{"items":[{"path":"src","name":"src","kind":"directory","subtitle":""},{"path":"src/session.ts","name":"session.ts","kind":"file","subtitle":"src","insertText":"@src/session.ts"}],"truncated":true,"incomplete":false}"##
    default:
      return ##"{"items":[],"truncated":false,"incomplete":false}"##
    }
  }
}

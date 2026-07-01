import AppKit
import CodeEditLanguages
import CodeEditSourceEditor
import ComposableArchitecture
import SwiftUI

/// The in-app editor surface, backed by `CodeEditSourceEditor` (the CodeEdit
/// project's editor). It owns its text buffer + native undo via a `Binding<String>`
/// and provides tree-sitter syntax highlighting across 40+ languages
/// (`CodeEditLanguages`), line numbers, a minimap, and find/replace out of the box.
///
/// The reducer (`EditorFeature`) remains the source of truth for the file's text,
/// load/save lifecycle, external-change reconciliation, git diff, and blame; the
/// view bridges those into the editor and overlays the diff toggle, blame bar, and
/// "changed on disk" banner.
struct EditorView: View {
  @Bindable var store: StoreOf<EditorFeature>

  /// Selection / scroll / find state owned by the editor. We read the caret line
  /// from here to drive inline blame and write a cursor position to jump to a
  /// find-in-files match.
  @State private var editorState = SourceEditorState()

  /// Stable editor configuration, built once. It must not change across renders:
  /// `CodeEditSourceEditor` applies config deltas via `didSetOnController`, which
  /// force-unwraps the controller's text view, so a config that mutated (e.g. with
  /// the load state) could fire before the view is ready and crash. The system
  /// colors in the theme adapt to Light/Dark at draw time regardless.
  @State private var configuration = SourceEditorConfiguration(
    appearance: .init(
      theme: CESEditorTheme.system,
      font: .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
      wrapLines: true
    )
  )

  var body: some View {
    content
      // A find-in-files open may seed a target line before or after the buffer
      // lands; reveal it once the file is loaded and whenever a new target arrives.
      .onChange(of: store.text) { _, _ in revealPendingLineIfReady() }
      .onChange(of: store.pendingScrollLine) { _, _ in revealPendingLineIfReady() }
      .onChange(of: store.isLoading) { _, isLoading in
        if !isLoading { revealPendingLineIfReady() }
      }
      .onAppear { revealPendingLineIfReady() }
  }

  /// The editor surface plus its hidden command buttons + toolbar overlay.
  private var content: some View {
    Group {
      if let loadError = store.loadError {
        errorState(message: loadError)
      } else if store.fileURL == nil {
        emptyState
      } else if store.showingDiff {
        DiffView(diff: store.diff, isLoading: store.isDiffLoading)
      } else if store.isLoading {
        // CodeEditSourceEditor's `Binding<String>` is one-way: it reads the text
        // only when the view mounts and never adopts later external changes. The
        // file loads asynchronously (`.open` → `.fileLoaded`), so we must wait for
        // the buffer to land before mounting the editor — otherwise it shows empty.
        // Re-mounting when `isLoading` cycles also picks up an external reload.
        ProgressView()
          .controlSize(.small)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        editor
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.background)
    // Diff + blame toggles sit at the top-trailing corner whenever a file is bound.
    .overlay(alignment: .topTrailing) {
      if store.fileURL != nil, store.loadError == nil {
        HStack(spacing: 6) {
          blameToggleButton
          diffToggleButton
        }
        .padding(8)
      }
    }
    // ⌘S — explicit save. Hidden command button so the shortcut is owned by the
    // focused editor without adding chrome. (CodeEditSourceEditor auto-saves
    // through the bound text, but ⌘S still forces a write + clears dirty.)
    .background {
      Button("Save") { store.send(.save) }
        .keyboardShortcut("s", modifiers: .command)
        .opacity(0)
        .accessibilityHidden(true)
    }
  }

  private var editor: some View {
    SourceEditor(
      editorTextBinding,
      language: editorLanguage,
      configuration: configuration,
      state: $editorState
    )
    // Re-mount when the buffer is (re)loaded from disk. CES reads its one-way string
    // binding only at mount, and the file loads asynchronously after the view first
    // appears, so without this the editor would render empty. `contentVersion` bumps
    // on every `.fileLoaded`; a plain edit leaves it unchanged, preserving undo.
    .id(store.contentVersion)
    .safeAreaInset(edge: .top, spacing: 0) {
      if store.externallyModified {
        externalChangeBanner
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if store.showingBlame {
        blameBar
      }
    }
  }

  /// Bridges the feature's plain `String` buffer to the editor. `CodeEditSourceEditor`
  /// owns the buffer + native undo; writes flow back as `.textChanged` (no direct
  /// state mutation in the view, per the `store_state_mutation_in_views` lint rule).
  /// On the user's own edit the new value already equals `store.text`, so the round
  /// trip is a no-op and the editor's undo stack is preserved. CES never re-reads the
  /// binding after mount, so an external load / reload is adopted by re-mounting the
  /// surface (`.id(store.contentVersion)`), not through this binding.
  private var editorTextBinding: Binding<String> {
    Binding(
      get: { store.text },
      set: { newValue in
        guard newValue != store.text else { return }
        store.send(.textChanged(newValue))
      }
    )
  }

  /// Tree-sitter language detected from the open file's extension (40+ languages).
  /// Falls back to plain text when the type isn't recognized.
  private var editorLanguage: CodeLanguage {
    guard let url = store.fileURL else { return .default }
    return CodeLanguage.detectLanguageFrom(url: url)
  }

  // MARK: - Blame

  /// Subtle bottom bar showing `git blame` for the line the caret is on. Dimmed /
  /// secondary so it never competes with the code.
  private var blameBar: some View {
    HStack(spacing: 8) {
      if store.isBlameLoading {
        ProgressView()
          .controlSize(.small)
        Text("Loading blame…")
          .foregroundStyle(.secondary)
      } else if let line = currentBlameLine {
        if line.isUncommitted {
          Label("Not committed yet", systemImage: "pencil")
            .foregroundStyle(.secondary)
        } else {
          Text(line.commit)
            .monospaced()
            .foregroundStyle(.secondary)
          Text(line.author)
            .foregroundStyle(.secondary)
          if let date = line.timestamp {
            Text(date, format: .relative(presentation: .named))
              .foregroundStyle(.tertiary)
          }
          Text(line.summary)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
      } else {
        Text("No blame for this line")
          .foregroundStyle(.tertiary)
      }
      Spacer(minLength: 0)
    }
    .font(.caption)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(.regularMaterial)
    .overlay(alignment: .top) {
      Divider()
    }
  }

  /// Blame attribution for the line the caret is currently on, resolved from the
  /// editor's first cursor position (1-based line). `nil` when no blame is loaded
  /// or the line isn't attributed.
  private var currentBlameLine: BlameLine? {
    guard let blame = store.blame else { return nil }
    let line = editorState.cursorPositions?.first?.start.line ?? 1
    return blame.line(line)
  }

  // MARK: - Toolbar toggles

  /// Toolbar button that toggles the working-tree-vs-HEAD diff view.
  private var diffToggleButton: some View {
    Button {
      store.send(.toggleDiff)
    } label: {
      Label("Diff", systemImage: "plusminus")
        .labelStyle(.iconOnly)
    }
    .buttonStyle(.bordered)
    .tint(store.showingDiff ? .accentColor : nil)
    .controlSize(.small)
    .help(store.showingDiff ? "Hide changes (return to editing)" : "Show changes since HEAD")
  }

  /// Toolbar button that toggles inline git blame for the focused line. Hidden in
  /// diff mode (blame applies to the editable buffer, not the diff panel).
  @ViewBuilder private var blameToggleButton: some View {
    if !store.showingDiff {
      Button {
        store.send(.toggleBlame)
      } label: {
        Label("Blame", systemImage: "person.text.rectangle")
          .labelStyle(.iconOnly)
      }
      .buttonStyle(.bordered)
      .tint(store.showingBlame ? .accentColor : nil)
      .controlSize(.small)
      .help(store.showingBlame ? "Hide git blame" : "Show git blame for the current line")
    }
  }

  // MARK: - Banners / states

  /// Non-blocking banner shown when the open file changed on disk while the buffer
  /// had unsaved edits. Reload discards local changes; Keep keeps them.
  private var externalChangeBanner: some View {
    HStack(spacing: 12) {
      Label("This file changed on disk", systemImage: "exclamationmark.triangle.fill")
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button("Reload") { store.send(.reloadFromDisk) }
        .help("Discard your local changes and reload the file from disk")
      Button("Keep My Changes") { store.send(.keepLocalChanges) }
        .help("Keep your edits; the next save overwrites the version on disk")
    }
    .font(.callout)
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(.regularMaterial)
    .overlay(alignment: .bottom) {
      Divider()
    }
  }

  private var emptyState: some View {
    ContentUnavailableView(
      "No File Open",
      systemImage: "doc.text",
      description: Text("Open a file to start editing.")
    )
  }

  private func errorState(message: String) -> some View {
    ContentUnavailableView {
      Label("Couldn't Open File", systemImage: "exclamationmark.triangle")
    } description: {
      Text(message)
    }
  }

  // MARK: - Find-in-files line jump

  /// Move the caret (and scroll) to `store.pendingScrollLine` once the buffer is
  /// loaded, then clear the pending jump. Reuses the editor's cursor state.
  private func revealPendingLineIfReady() {
    guard let line = store.pendingScrollLine, !store.isLoading, store.loadError == nil else { return }
    editorState.cursorPositions = [CursorPosition(line: line, column: 1)]
    store.send(.scrollLineConsumed)
  }
}

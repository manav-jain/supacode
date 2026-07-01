import AppKit
import CodeEditSourceEditor

/// Builds a `CodeEditSourceEditor` `EditorTheme` from system colors so the editor
/// adapts to Light/Dark automatically and stays consistent with the rest of the
/// app's chrome. Per the project's UX standard we use only system-provided colors
/// (no custom hex). `CodeEditSourceEditor` maps tree-sitter capture names onto
/// these named attributes internally.
enum CESEditorTheme {
  static var system: EditorTheme {
    EditorTheme(
      text: .init(color: .labelColor),
      insertionPoint: .controlAccentColor,
      invisibles: .init(color: .tertiaryLabelColor),
      background: .textBackgroundColor,
      lineHighlight: .unemphasizedSelectedContentBackgroundColor,
      selection: .selectedTextBackgroundColor,
      keywords: .init(color: .systemPink, bold: true),
      commands: .init(color: .systemBlue),
      types: .init(color: .systemPurple),
      attributes: .init(color: .systemTeal),
      variables: .init(color: .labelColor),
      values: .init(color: .systemOrange),
      numbers: .init(color: .systemOrange),
      strings: .init(color: .systemRed),
      characters: .init(color: .systemRed),
      comments: .init(color: .secondaryLabelColor, italic: true)
    )
  }
}

import SwiftUI

/// Change Voice: every installed system voice, the reading language's own voices first and Premium and Enhanced
/// voices first within each group. Tapping a voice chooses it and plays a sample; the choice applies from the next
/// reply read.
struct VoicePickerSheet: View {
  let voice: VoiceModel
  @State private var language: VoiceLanguage
  @State private var voices: [VoiceOption] = []
  @Environment(\.dismiss) private var dismiss

  init(voice: VoiceModel) {
    self.voice = voice
    _language = State(initialValue: voice.language)
  }

  private var chosen: String? {
    voice.chosenVoices[language].flatMap { id in voices.contains { $0.id == id } ? id : nil }
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          Picker("Reading language", selection: $language) {
            ForEach(VoiceLanguage.allCases, id: \.self) { Text(verbatim: $0.name).tag($0) }
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("voice-picker-language")
        } footer: {
          Text("Replies in this language are read with the voice you choose.")
        }
        Section {
          row(title: "Automatic", detail: "Best installed voice", id: nil)
        }
        ForEach(VoiceCatalog.sections(for: language, voices: voices)) { section in
          Section(section.title) {
            ForEach(section.options) { option in
              row(title: option.name, detail: detail(for: option, in: section), id: option.id)
            }
          }
        }
        Section {
          EmptyView()
        } footer: {
          Text("Download Enhanced and Premium voices in Settings › Accessibility › Spoken Content › Voices.")
        }
      }
      .navigationTitle("Change Voice")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .accessibilityIdentifier("voice-picker-done")
        }
      }
    }
    .tint(Palette.ink)
    .onAppear { voices = voice.installedVoices() }
    .onDisappear {
      // A sample still playing stops with the sheet; a reply being read keeps going.
      if voice.isReadingAloud, voice.speakingEntryId == nil {
        voice.interrupt()
      }
    }
    .accessibilityIdentifier("voice-picker")
  }

  private func detail(for option: VoiceOption, in section: VoiceCatalog.Section) -> String? {
    let quality = option.quality.label
    guard section.title != language.name else { return quality }
    let region = Locale.current.localizedString(forIdentifier: option.language) ?? option.language
    return [quality, region].compactMap(\.self).joined(separator: " · ")
  }

  private func row(title: String, detail: String?, id: String?) -> some View {
    Button {
      voice.chooseVoice(id, for: language)
      voice.previewVoice(id, for: language)
    } label: {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: title).foregroundStyle(Palette.ink)
          if let detail, !detail.isEmpty {
            Text(verbatim: detail)
              .font(.caption)
              .foregroundStyle(Palette.inkSecondary)
          }
        }
        Spacer()
        if chosen == id {
          Image(systemName: "checkmark")
            .font(.body.weight(.semibold))
            .foregroundStyle(Palette.working)
            .accessibilityHidden(true)
        }
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(chosen == id ? .isSelected : [])
    .accessibilityHint("Chooses this voice and plays a sample")
    .accessibilityIdentifier("voice-option-\(id ?? "automatic")")
  }
}

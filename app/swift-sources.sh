# Shared Swift sources. Callers set HERE to the app directory before sourcing.
MGF_SWIFT_SOURCES=(
  # Core
  "$HERE/Core/Paths.swift"
  "$HERE/Core/System.swift"
  "$HERE/Core/Locking.swift"
  "$HERE/Core/Settings.swift"
  "$HERE/Core/Catalog.swift"
  "$HERE/Core/Library.swift"

  # Features
  "$HERE/Features/Engine.swift"
  "$HERE/Features/GameMode.swift"
  "$HERE/Features/ShaderCache.swift"
  "$HERE/Features/AWDL.swift"
  "$HERE/Features/Fans.swift"
  "$HERE/Features/Pad.swift"
  "$HERE/Features/PadTester.swift"
  "$HERE/Features/Probe.swift"
  "$HERE/Features/AppUpdate.swift"
  "$HERE/Features/Automation.swift"

  # UI
  "$HERE/UI/Components/UIStyles.swift"
  "$HERE/UI/State/AppModel.swift"
  "$HERE/UI/State/AppModel+Games.swift"
  "$HERE/UI/State/AppModel+Improvements.swift"
  "$HERE/UI/State/AppModel+Controllers.swift"
  "$HERE/UI/State/AppModel+Updates.swift"
  "$HERE/UI/State/AppModel+Reports.swift"
  "$HERE/UI/Views/UpdateBanners.swift"
  "$HERE/UI/Views/GamesView.swift"
  "$HERE/UI/Views/ImprovementsView.swift"
  "$HERE/UI/Views/ControllersView.swift"
  "$HERE/UI/Views/ReportView.swift"
  "$HERE/UI/Views/SettingsView.swift"
  "$HERE/UI/Views/InstructionsView.swift"
  "$HERE/UI/Views/FansGamesSheet.swift"
  "$HERE/UI/Views/GameModeExclusionsSheet.swift"
  "$HERE/UI/Views/MenuBar.swift"
  "$HERE/UI/App/MacGameFixApp.swift"
  "$HERE/UI/App/CLI.swift"
)

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Polkit
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "PolkitModel.js" as PolkitModel

Item {
  id: root

  property string fontFamily: Style.font.menuFamily
  // Bound to the central [polkit] section in shell.toml via Commons.Color.qml.
  property color accent: Commons.Color.polkit.accent
  property color background: Commons.Color.polkit.background
  property color foreground: Commons.Color.polkit.text
  property color border: Commons.Color.polkit.border
  property color borderError: Commons.Color.polkit.borderError
  property var borderSpec: Border.flat(errorFlash ? borderError : border, 1)
  property color scrim: Commons.Color.polkit.scrim
  readonly property int cornerRadius: Style.cornerRadius
  property int contentMargin: Style.spacing.panelPadding
  property int fieldHeight: Math.max(Style.space(42), Style.spacing.controlHeight)

  property bool closing: false
  property bool submitted: false
  property string currentMessage: ""
  property string currentActionId: ""
  property string currentPrompt: ""
  property string currentSupplementary: ""
  property string shortCommand: ""
  property string resolvedCommand: ""
  property string expectedReason: ""
  property var expectedLabels: []
  property var ansiPalette: ({})
  property var zshHighlightStyles: ({})
  property bool copiedFeedback: false
  readonly property var syntaxPalette: ({
    command: ansiPalette.color2 || String(root.accent),
    danger: ansiPalette.color1 || String(Commons.Color.urgent),
    flag: ansiPalette.color3 || String(root.accent),
    path: ansiPalette.color6 || String(root.foreground),
    string: ansiPalette.color3 || String(root.foreground),
    operator: ansiPalette.color1 || String(Commons.Color.urgent),
    variable: ansiPalette.color5 || String(root.accent),
    muted: ansiPalette.color8 || String(Commons.Color.muted),
    foreground: ansiPalette.foreground || String(root.foreground)
  })
  readonly property string highlightedCommand: PolkitModel.highlightCommand(displayCommand, syntaxPalette, zshHighlightStyles)
  property bool responseRequired: false
  property bool responseVisible: false
  property bool failed: false
  property bool errorFlash: false
  // pam_fprintd appears in the polkit PAM stack (a sensor is enrolled).
  property bool fingerprintConfigured: false
  // Lid shut right now — the reader is physically unreachable, so we fall back
  // to the password even when a sensor is enrolled. Refreshed per request.
  property bool laptopClosed: false
  property int shakeOffset: 0

  readonly property bool dialogVisible: polkitAgent.isActive || closing
  // We show one method at a time. Fingerprint owns the dialog while PAM is
  // waiting on the reader (lid open, sensor enrolled); the moment PAM asks for
  // a password — including immediately when the lid is shut and the clamshell
  // gate skips pam_fprintd — we switch to the password field instead.
  readonly property bool fingerprintMode: fingerprintConfigured && !laptopClosed && dialogVisible && !responseRequired && !submitted && !errorFlash
  readonly property int cardWidth: {
    var maxW = Math.min(Style.space(620), Math.max(Style.space(320), panel.width - Style.gapsOut * 2))
    if (fingerprintMode && !hasCommand && expectedReason.length === 0) {
      return Math.min(fieldHeight + contentMargin * 2, maxW)
    }
    var minW = Math.min(maxW, Style.space(380))
    var desired = Math.max(
      headerMeasure.implicitWidth,
      hasCommand ? (cmdMeasure.implicitWidth + Style.space(20)) : 0
    ) + contentMargin * 2
    return Math.max(minW, Math.min(maxW, desired))
  }
  readonly property int cardHeight: {
    var maxH = panel.height > 0 ? panel.height - Style.gapsOut * 2 : Style.space(480)
    return Math.min(cardContent.implicitHeight + contentMargin * 2, maxH)
  }

  readonly property string displayCommand: resolvedCommand || shortCommand
  readonly property bool hasCommand: displayCommand.length > 0
  readonly property string targetUser: PolkitModel.extractTargetUser(currentMessage)
  readonly property string headerText: {
    if (expectedReason.length > 0) return expectedReason
    if (hasCommand) {
      return targetUser ? ("Authorize running as " + targetUser) : I18n.t("polkit.authenticationNeeded")
    }
    return authorizationLabel(currentMessage)
  }

  readonly property string resolverScriptPath: {
    var url = Qt.resolvedUrl("resolve-pkexec.py").toString()
    return url.indexOf("file://") === 0 ? decodeURIComponent(url.slice(7)) : url
  }

  function authorizationLabel(message) {
    return message ? PolkitModel.authorizationLabel(message, I18n.t) : I18n.t("polkit.authenticationNeeded")
  }

  function loadPamConfig(raw) {
    fingerprintConfigured = PolkitModel.fingerprintConfiguredFromPamConfig(raw)
  }

  function refreshLidState() {
    if (!laptopClosedProc.running) laptopClosedProc.running = true
  }

  function resolveFullCommand(cmd) {
    resolvedCommand = ""
    if (!cmd) return
    if (resolveCmdProc.running) resolveCmdProc.running = false
    resolveCmdProc.command = ["python3", root.resolverScriptPath, cmd]
    resolveCmdProc.running = true
  }

  function copyTextToClipboard(text) {
    var payload = String(text || "")
    if (!payload) return
    if (copyProc.running) copyProc.running = false
    copyProc.command = ["wl-copy", "--", payload]
    copyProc.running = true
    copiedFeedback = true
    copiedTimer.restart()
  }

  function resetSnapshot() {
    currentMessage = ""
    currentActionId = ""
    currentPrompt = ""
    currentSupplementary = ""
    shortCommand = ""
    resolvedCommand = ""
    expectedReason = ""
    copiedFeedback = false
    responseRequired = false
    responseVisible = false
    failed = false
    errorFlash = false
    submitted = false
    passwordInput.text = ""
  }

  function syncFromFlow() {
    var flow = polkitAgent.flow
    if (!flow) return

    var nextMessage = String(flow.message || "")
    var nextActionId = String(flow.actionId || "")
    var messageChanged = nextMessage !== currentMessage

    currentMessage = nextMessage
    currentActionId = nextActionId
    currentPrompt = String(flow.inputPrompt || "")
    currentSupplementary = String(flow.supplementaryMessage || "")
    responseRequired = !!flow.isResponseRequired
    responseVisible = !!flow.responseVisible
    failed = !!flow.failed

    if (messageChanged) {
      shortCommand = PolkitModel.extractCommand(currentMessage)
      var match = PolkitModel.consumeExpectedLabel(expectedLabels, shortCommand, Date.now(), 60000)
      expectedLabels = match.entries
      expectedReason = match.label
      if (shortCommand) resolveFullCommand(shortCommand)
      else resolvedCommand = ""
    }

    if (responseRequired) submitted = false
  }

  function beginFlow() {
    closeTimer.stop()
    closing = false
    submitted = false
    passwordInput.text = ""
    refreshLidState()
    syncFromFlow()
    Qt.callLater(refocus)
  }

  function refocus() {
    if (!dialogVisible) return
    // In fingerprint mode there is no field to type into — park focus on the
    // key catcher so Escape still cancels; otherwise focus the password field.
    if (fingerprintMode) keyCatcher.forceActiveFocus()
    else passwordInput.forceActiveFocus()
  }

  function submitResponse() {
    var flow = polkitAgent.flow
    if (!flow || !flow.isResponseRequired) return
    submitted = true
    errorFlash = false
    flow.submit(passwordInput.text)
    passwordInput.text = ""
    keyCatcher.forceActiveFocus()
  }

  function cancelRequest() {
    var flow = polkitAgent.flow
    passwordInput.text = ""
    submitted = false
    closing = true
    closeTimer.restart()
    if (flow) flow.cancelAuthenticationRequest()
  }

  function triggerFailureFeedback() {
    submitted = false
    errorFlash = true
    passwordInput.text = ""
    errorTimer.restart()
    shakeAnimation.restart()
    Qt.callLater(refocus)
  }

  IpcHandler {
    target: "omarchy.polkit"

    function expect(command: string, label: string): string {
      var cmd = String(command || "")
      var text = String(label || "").replace(/[\r\n\t]+/g, " ").trim()
      if (!cmd || !text) return "ignored"
      var now = Date.now()
      var next = PolkitModel.pruneExpected(root.expectedLabels, now, 60000)
      next.push({ command: cmd, label: text, at: now })
      root.expectedLabels = next
      return "ok"
    }
  }

  Timer {
    id: closeTimer
    interval: 300
    repeat: false
    onTriggered: {
      closing = false
      resetSnapshot()
    }
  }

  Timer {
    id: errorTimer
    interval: 1200
    repeat: false
    onTriggered: root.errorFlash = false
  }

  Timer {
    id: copiedTimer
    interval: 1400
    repeat: false
    onTriggered: root.copiedFeedback = false
  }

  Process {
    id: copyProc
  }

  SequentialAnimation {
    id: shakeAnimation
    NumberAnimation { target: root; property: "shakeOffset"; to: -8; duration: Style.duration(35); easing.type: Easing.OutQuad }
    NumberAnimation { target: root; property: "shakeOffset"; to: 8; duration: Style.duration(50); easing.type: Easing.InOutQuad }
    NumberAnimation { target: root; property: "shakeOffset"; to: 0; duration: Style.duration(55); easing.type: Easing.OutQuad }
  }

  FileView {
    id: themeColorsFile
    path: Commons.Color.currentThemePath + "/colors.toml"
    watchChanges: true
    printErrors: false
    onLoaded: root.ansiPalette = PolkitModel.parseAnsiPalette(text())
    onFileChanged: reload()
  }

  FileView {
    id: zshThemeFile
    path: Commons.Color.currentThemePath + "/zsh-syntax-highlighting.zsh"
    watchChanges: true
    printErrors: false
    onLoaded: root.zshHighlightStyles = PolkitModel.parseZshHighlightStyles(text())
    onLoadFailed: root.zshHighlightStyles = ({})
    onFileChanged: reload()
  }

  Connections {
    target: Commons.Color
    function onBackgroundChanged() { themeColorsFile.reload(); zshThemeFile.reload() }
    function onAccentChanged() { themeColorsFile.reload(); zshThemeFile.reload() }
  }

  FileView {
    path: "/etc/pam.d/polkit-1"
    watchChanges: true
    printErrors: false
    onLoaded: root.loadPamConfig(text())
    onLoadFailed: root.fingerprintConfigured = false
    onFileChanged: reload()
  }

  Process {
    id: laptopClosedProc
    command: ["bash", "-c", "omarchy-hw-laptop-closed && echo closed || echo open"]
    stdout: StdioCollector { id: laptopClosedOut; waitForEnd: true }
    onExited: root.laptopClosed = String(laptopClosedOut.text || "").trim() === "closed"
  }

  Process {
    id: resolveCmdProc
    stdout: StdioCollector { id: resolveCmdOut; waitForEnd: true }
    onExited: {
      var full = String(resolveCmdOut.text || "")
      if (full.length > 0 && root.dialogVisible) {
        root.resolvedCommand = full
      }
    }
  }

  PolkitAgent {
    id: polkitAgent
    path: "/org/omarchy/PolkitAgent"

    onAuthenticationRequestStarted: root.beginFlow()
    onIsActiveChanged: {
      if (isActive) root.syncFromFlow()
      else if (!root.closing) root.resetSnapshot()
    }
    onIsRegisteredChanged: {
      if (isRegistered) console.log("agent-root polkit agent registered")
      else console.warn("agent-root polkit agent is not registered; another agent may be running")
    }
  }

  Connections {
    target: polkitAgent.flow

    function onIsResponseRequiredChanged() {
      root.syncFromFlow()
      if (!polkitAgent.flow || !polkitAgent.flow.isResponseRequired) passwordInput.text = ""
      Qt.callLater(root.refocus)
    }

    function onInputPromptChanged() { root.syncFromFlow() }
    function onResponseVisibleChanged() { root.syncFromFlow() }
    function onSupplementaryMessageChanged() { root.syncFromFlow() }
    function onFailedChanged() { root.syncFromFlow() }

    function onAuthenticationFailed() {
      root.syncFromFlow()
      root.triggerFailureFeedback()
    }

    function onAuthenticationSucceeded() {
      root.closing = true
      closeTimer.restart()
    }

    function onAuthenticationRequestCancelled() {
      root.closing = true
      closeTimer.restart()
    }
  }

  PanelWindow {
    id: panel
    // Right-to-left languages read this window mirrored.
    Binding { target: panel.contentItem; property: "LayoutMirroring.enabled"; value: Commons.I18n.rightToLeft }
    Binding { target: panel.contentItem; property: "LayoutMirroring.childrenInherit"; value: true }

    visible: root.dialogVisible
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "omarchy-polkit"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.refocus()
    }

    // Hidden single-line metrics so the unified card stays compact for short
    // commands and widens cleanly up to maxW for longer ones.
    Text {
      id: headerMeasure
      visible: false
      textFormat: Text.PlainText
      text: root.headerText
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }

    Text {
      id: cmdMeasure
      visible: false
      textFormat: Text.PlainText
      text: root.displayCommand
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
    }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: root.cardHeight
      radius: root.cornerRadius
      anchors.centerIn: parent
      anchors.horizontalCenterOffset: root.shakeOffset
      color: root.background
      borderSpec: root.borderSpec
      padding: root.contentMargin

      MouseArea { anchors.fill: parent; onClicked: root.refocus() }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true

        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          if (event.key === Qt.Key_Escape) {
            root.cancelRequest()
            event.accepted = true
          } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (root.responseRequired) root.submitResponse()
            event.accepted = true
          }
        }
      }

      Column {
        id: cardContent
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: card.contentLeftInset
        anchors.rightMargin: card.contentRightInset
        anchors.topMargin: card.contentTopInset
        spacing: Style.space(12)

        // Top section: reason + full, clearly visible command.
        Column {
          id: promptSection
          visible: root.headerText.length > 0 || root.hasCommand
          width: parent.width
          spacing: Style.space(8)

          Item {
            visible: root.headerText.length > 0 || root.hasCommand
            width: parent.width
            height: Math.max(headerLabel.implicitHeight, copyBtn.visible ? copyBtn.height : 0)

            Text {
              id: headerLabel
              visible: root.headerText.length > 0
              anchors.left: parent.left
              anchors.right: copyBtn.visible ? copyBtn.left : parent.right
              anchors.rightMargin: copyBtn.visible ? Style.space(8) : 0
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: root.headerText
              color: root.foreground
              opacity: root.expectedReason.length > 0 ? 0.9 : 0.68
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              font.weight: root.expectedReason.length > 0 ? Font.Medium : Font.Normal
              wrapMode: Text.Wrap
            }

            Rectangle {
              id: copyBtn
              visible: root.hasCommand
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              width: copyRow.implicitWidth + Style.space(12)
              height: Style.space(22)
              radius: Math.max(0, root.cornerRadius - Style.space(2))
              color: copyMouse.containsMouse ? Util.alpha(root.foreground, 0.14) : Util.alpha(root.foreground, 0.06)

              Row {
                id: copyRow
                anchors.centerIn: parent
                spacing: Style.space(5)

                Text {
                  textFormat: Text.PlainText
                  text: root.copiedFeedback ? "\uf00c" : "\uf0c5"
                  color: root.copiedFeedback ? root.accent : root.foreground
                  opacity: root.copiedFeedback ? 1.0 : 0.7
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }

                Text {
                  textFormat: Text.PlainText
                  text: root.copiedFeedback ? "Copied" : "Copy"
                  color: root.copiedFeedback ? root.accent : root.foreground
                  opacity: root.copiedFeedback ? 1.0 : 0.7
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
              }

              MouseArea {
                id: copyMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  root.copyTextToClipboard(root.displayCommand)
                  root.refocus()
                }
              }
            }
          }

          Rectangle {
            id: commandWell
            visible: root.hasCommand
            width: parent.width
            readonly property int padX: Style.space(10)
            readonly property int padY: Style.space(8)
            readonly property int maxScrollHeight: Math.min(Style.space(220), Math.max(Style.space(96), Math.round(panel.height * 0.35)))
            height: Math.min(commandText.implicitHeight, maxScrollHeight) + padY * 2
            radius: Math.max(0, root.cornerRadius - Style.space(2))
            color: Util.alpha(root.foreground, 0.07)
            border.width: Math.max(1, Style.space(1))
            border.color: Util.alpha(root.foreground, 0.14)

            Flickable {
              id: commandFlick
              anchors.fill: parent
              anchors.leftMargin: commandWell.padX
              anchors.rightMargin: commandWell.padX
              anchors.topMargin: commandWell.padY
              anchors.bottomMargin: commandWell.padY
              contentWidth: width
              contentHeight: commandText.implicitHeight
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              interactive: contentHeight > height

              TextEdit {
                id: commandText
                width: commandFlick.width
                readOnly: true
                selectByMouse: true
                activeFocusOnPress: true
                textFormat: TextEdit.RichText
                text: root.highlightedCommand
                color: root.foreground
                selectionColor: Util.alpha(root.accent, 0.45)
                selectedTextColor: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                wrapMode: TextEdit.Wrap
                Keys.onPressed: function(event) {
                  if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_C) {
                    var sel = commandText.selectedText
                    root.copyTextToClipboard(sel && sel.length > 0 ? sel : root.displayCommand)
                    event.accepted = true
                  } else if (event.key === Qt.Key_Escape) {
                    root.cancelRequest()
                    event.accepted = true
                  } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    if (root.responseRequired) root.submitResponse()
                    event.accepted = true
                  }
                }
              }
            }
          }

          Text {
            visible: root.hasCommand && commandFlick.contentHeight > commandFlick.height
            width: parent.width
            textFormat: Text.PlainText
            text: "Scroll to view full command"
            color: root.foreground
            opacity: 0.5
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            horizontalAlignment: Text.AlignRight
          }
        }

        Rectangle {
          visible: promptSection.visible
          width: parent.width
          height: Math.max(1, Style.space(1))
          color: Util.alpha(root.foreground, 0.12)
        }

        // Fingerprint sensor icon (centered) when waiting on fprintd.
        Item {
          visible: root.fingerprintMode
          width: parent.width
          height: root.fieldHeight

          OpticalGlyph {
            anchors.centerIn: parent
            width: Math.round(root.fieldHeight * 0.7)
            height: width
            text: "\udb80\ude37"
            fontFamily: root.fontFamily
            fontSize: Math.round(root.fieldHeight * 0.7)
            color: root.errorFlash ? Commons.Color.polkit.textError : root.accent
          }
        }

        // Password input row.
        Row {
          id: cardRow
          visible: !root.fingerprintMode
          width: parent.width
          height: root.fieldHeight
          spacing: Style.space(14)

          Text {
            text: "\uf023"
            color: root.errorFlash ? Commons.Color.polkit.textError : root.accent
            font.family: root.fontFamily
            font.pixelSize: Style.font.iconLarge
            width: Style.space(26)
            height: root.fieldHeight
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
          }

          Item {
            width: parent.width - Style.space(40)
            height: root.fieldHeight

            TextInput {
              id: passwordInput
              anchors.fill: parent
              verticalAlignment: TextInput.AlignVCenter
              activeFocusOnPress: true
              clip: true
              selectionColor: Util.alpha(root.accent, 0.45)
              selectedTextColor: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.iconLarge
              echoMode: root.responseVisible ? TextInput.Normal : TextInput.Password
              passwordCharacter: "\u2022"
              color: root.errorFlash ? Commons.Color.polkit.textError : root.foreground
              cursorVisible: activeFocus && !root.submitted && !root.errorFlash
              readOnly: root.submitted || root.errorFlash
              enabled: root.dialogVisible
              onAccepted: root.submitResponse()
              Keys.onPressed: function(event) {
                if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_C && passwordInput.text.length === 0 && root.hasCommand) {
                  root.copyTextToClipboard(root.displayCommand)
                  event.accepted = true
                } else if (event.key === Qt.Key_Escape) {
                  root.cancelRequest()
                  event.accepted = true
                }
              }
            }

            Text {
              textFormat: Text.PlainText
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              text: root.errorFlash ? I18n.t("polkit.wrong") : (root.submitted ? I18n.t("polkit.checking") : I18n.t("polkit.enterPassword"))
              color: root.errorFlash ? Commons.Color.polkit.textError : root.foreground
              opacity: root.errorFlash ? 1 : 0.36
              font.family: root.fontFamily
              font.pixelSize: Style.font.iconLarge
              elide: Text.ElideRight
              visible: passwordInput.text.length === 0
            }

            Rectangle {
              width: Math.max(1, Style.space(2))
              height: Style.space(24)
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              color: root.errorFlash ? Commons.Color.polkit.textError : root.foreground
              visible: passwordInput.visible && passwordInput.activeFocus && passwordInput.text.length === 0 && !root.submitted && !root.errorFlash
            }

            MouseArea {
              anchors.fill: parent
              acceptedButtons: Qt.LeftButton
              enabled: passwordInput.visible
              onClicked: passwordInput.forceActiveFocus()
            }
          }
        }
      }
    }
  }
}

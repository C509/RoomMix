import SwiftUI

/// Редкие настройки приложения: автозапуск и подсказка хоткея. Отдельного окна настроек нет.
struct SettingsMenu: View {
    let loginItem: LoginItem

    var body: some View {
        Menu {
            Toggle("Открывать при входе", isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) }))
                .disabled(!loginItem.isInstalled && !loginItem.isEnabled)
            if !loginItem.isInstalled {
                Text("Автозапуск - только из папки «Программы» (make install)")
            } else if loginItem.needsApproval {
                Text("Разрешите RoomMix в «Объекты входа»")
            }
            Divider()
            Text("Открыть меню: \(GlobalHotKey.openPopover.title)")
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Настройки")
    }
}

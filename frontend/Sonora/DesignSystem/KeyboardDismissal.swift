import SwiftUI
import UIKit

enum Keyboard {
    /// Убирает клавиатуру с любого поля, включая строку поиска: активное поле
    /// перестаёт быть первым ответчиком.
    @MainActor
    static func dismiss() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}

/// Кнопка «Готово» над клавиатурой и скрытие клавиатуры прокруткой вниз.
///
/// Ставится один раз на корень экрана: иначе над клавиатурой появится несколько кнопок.
private struct KeyboardDismissalModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Готово") {
                        Keyboard.dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
    }
}

extension View {
    func dismissesKeyboard() -> some View {
        modifier(KeyboardDismissalModifier())
    }

    /// Касание пустого места убирает клавиатуру. Для экранов без прокрутки,
    /// где жест прокрутки не сработает.
    func dismissesKeyboardOnTap() -> some View {
        contentShape(Rectangle())
            .onTapGesture {
                Keyboard.dismiss()
            }
    }
}

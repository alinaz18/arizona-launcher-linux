# Arizona Launcher для macOS (SwiftUI, бета)

Нативное приложение для macOS 13+. Сама игра — программа Windows и запускается через Wine (на Apple Silicon нужна Rosetta 2).

1. Установите Wine Devel или Wine Stable в «Программы» (https://github.com/Gcenx/macOS_Wine_builds/releases).
2. Apple Silicon: `softwareupdate --install-rosetta`.
3. По желанию: `brew install winetricks` — тогда лаунчер поставит Visual C++, DirectX 9 и шрифты.
4. Перетащите приложение из DMG в Applications. Сертификата Apple нет: разрешите запуск в «Конфиденциальность и безопасность».

Нет DXVK, размытия, графика онлайна и значка из официального лаунчера. Запуск игры на настоящем Mac не проверялся.

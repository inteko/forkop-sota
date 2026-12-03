# Ядро для серверов VLESS SOTA

Установщик ставит ядро из [inteko/sing-box-forkop](https://github.com/inteko/sing-box-forkop). Это форк [ushan0v/sing-box-forkop](https://github.com/ushan0v/sing-box-forkop) с патчем `sing-box-forkop-reality-client-version.patch`. Начиная с релиза v1.14.4-r2, в форке есть все сборки (tiny, base и full) для всех архитектур.

Патч добавляет параметр сервера `tls.reality.client_version`, версию клиента в session id REALITY в виде `major.minor.patch`. Без параметра ядро, как и раньше, называет себя 26.7.11. Серверы VLESS SOTA пускают только клиента версии 1.8.1.

Сборка добавляет тег `with_reality_client_version`. Он не включает никакого кода, а только сообщает Forkop, что ядро понимает параметр. Без тега Forkop параметр не пишет, иначе ядро не приняло бы конфигурацию целиком.

## Новая версия ядра

Когда выходит новая версия ushan0v/sing-box-forkop:

1. Влейте её тег в `main` форка и примените патч, если он ещё не там.
2. Поставьте тег `vX.Y.Z-rN` с номером ревизии выше, чем у upstream.
3. Запустите в форке **Actions → OpenWrt packages → Run workflow** от этого тега с галочкой **release**.
4. Опубликуйте черновик релиза, который создаст workflow.

Сборка одного пакета локально, для роутера aarch64_cortex-a53:

```sh
./build.sh -v tiny -a aarch64_cortex-a53 -f ipk
```

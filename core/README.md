# Ядро для серверов VLESS SOTA

`sing-box-forkop-reality-client-version.patch` добавляет в [sing-box-forkop](https://github.com/ushan0v/sing-box-forkop) v1.14.4-r1 (коммит `60d96c9`) параметр сервера `tls.reality.client_version`, версию клиента в session id REALITY в виде `major.minor.patch`. Без параметра ядро, как и раньше, называет себя 26.7.11. Серверы VLESS SOTA пускают только клиента версии 1.8.1.

Сборка добавляет тег `with_reality_client_version`. Он не включает никакого кода, а только сообщает Forkop, что ядро понимает параметр. Без тега Forkop параметр не пишет, иначе ядро не приняло бы конфигурацию целиком.

Сборка на Linux с Go 1.26, для роутера aarch64_cortex-a53:

```sh
git clone https://github.com/ushan0v/sing-box-forkop.git
cd sing-box-forkop
git checkout 60d96c99815a672712915a5c00114bf0f690ad80
git apply /path/to/sing-box-forkop-reality-client-version.patch
./build.sh -v tiny -a aarch64_cortex-a53 -f ipk -V 1.14.4-r1+1
```

Пакет появится в `dist/`. На роутере его ставят через `opkg install --force-reinstall`, потому что opkg считает версию той же, что у 1.14.4-r1.

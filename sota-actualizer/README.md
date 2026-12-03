# sota-actualizer

`sota-actualizer` — программа SOTA (Cat Connect Oy) из пакета `sota-connect-router-actualizer-arm64.ipk` версии 0.7.20-r1. Когда адрес API SOTA заблокирован, она находит новый. Forkop вызывает её сам, если она лежит в `/usr/bin/sota-actualizer`. Подробнее об этом в разделе [Ключ SOTA](../docs/connections/subscriptions.md#заблокированный-адрес-api).

Программа закрытая, собрана для aarch64, исходников у неё нет. Это двоичный файл из пакета SOTA без изменений, sha256 `056fc2deeae26bc0edadd8c5f84bb401238f9ea16e598d1e6ed67b51a86bc39b`.

Пакет SOTA зависит от `podkop`, поэтому рядом с Forkop он не устанавливается. `package.sh` собирает пакет без этой зависимости, и он же лежит в релизах:

```sh
./package.sh dist
```

Установка на роутере:

```sh
opkg install /tmp/sota-actualizer_0.7.20-r1_aarch64.ipk
```

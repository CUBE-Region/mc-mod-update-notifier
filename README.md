# mc-mod-update-notifier

GitHub Actions で `https://miniaturia.club/mt1122` と `https://cocricot.pics/ja/download` の Minecraft 1.12.2 向け最新リリースを監視し、更新があれば Discord Webhook に通知します。

## 監視対象

- MiniaTuria Mod 1.12.2
- cocricot 1.12.2 の `Resourcepack & MOD`

## 必要な設定

1. GitHub リポジトリの `Settings > Secrets and variables > Actions` で `DISCORD_WEBHOOK_URL` を追加する
2. GitHub Actions を有効化する

## 動作

- `schedule` と `workflow_dispatch` で [`scripts/check_releases.sh`](./scripts/check_releases.sh) を実行します
- GitHub Actions cache から前回の `state/releases.json` を復元して比較します
- 初回実行も Discord に通知し、その結果を `state/releases.json` に保存します
- 2 回目以降も、保存済み state と差分があったときだけ Discord に通知します
- 通知成功後に `state/releases.json` を cache へ保存して次回比較に使います

## ローカル確認

```bash
DRY_RUN=true bash ./scripts/check_releases.sh
```

`DRY_RUN=true` では Discord 通知も state 更新も行いません。

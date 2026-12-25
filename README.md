# passwordless-sudo

sudo のパスワードなしを、必要な間だけ入れたり切ったりする小さなスクリプトです。
[Omarchy](https://omarchy.org/) の passwordless sudo 相当を、単体で使えるようにしたものです。

AI エージェントに sudo が要る作業を任せたいときや、セットアップ作業で何度も
パスワードを聞かれたくないときに使います。

## 使い方

```bash
passwordless-sudo on          # 有効にする（切るまで続く）
passwordless-sudo on 2h       # 2時間後に自動で切れる（例: 30min, 1h30min）
passwordless-sudo off         # 無効にする
passwordless-sudo status      # 今の状態と、自動で切れるまでの残り時間
passwordless-sudo toggle      # 状態を反転する
passwordless-sudo check       # エージェント向け。1行出力と終了コード 0/1
```

時間付きで有効にした場合は、再起動しても切れます。

## 仕組み

- `/etc/sudoers.d/90-passwordless-<user>` に `NOPASSWD: ALL` の規則を置きます
  （設置前に `visudo` で検証し、全体の確認に失敗したら戻します）
- 時間指定がある場合は systemd タイマーで期限後に規則を削除します
- 時間内に再起動した場合は、tmpfiles 設定により起動時に規則が削除されます

## インストール

```bash
install -m 0755 passwordless-sudo ~/.local/bin/passwordless-sudo
```

依存: bash、systemd、visudo（sudo）、python3（`status` の残り時間表示のみ）

## 注意

有効な間は、同じユーザーで動くすべてのプロセス（AI エージェント含む）が
確認なしで root になれます。必要な間だけ有効にして、終わったら切ってください。
時間付き（`on 30min` など）の利用を推奨します。

## ライセンス

MIT

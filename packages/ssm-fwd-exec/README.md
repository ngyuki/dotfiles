# ssm-fwd-exec

AWS SSM Session Manager でポートフォワードを張り、そのトンネルを使って手元でコマンド（mysql、psql、curl、bash など）を実行します。
コマンドが終わったら、トンネルも閉じます。

インスタンスに入ってコマンドを実行するツール（`aws ssm start-session` でのシェル接続や `send-command`）ではありません。
トンネルを張るのも、コマンドを動かすのも手元です。

```sh
ssm-fwd-exec -t i-0123456789abcdef0 -p 3306 -h mydb.xxxx.ap-northeast-1.rds.amazonaws.com -e MYSQL_TCP_PORT -- \
    mysql --protocol=TCP -h 127.0.0.1 -u admin -p
```

## 必要なもの

- bash 4.3 以降（macOS の `/bin/bash` 3.2 では動きません。Homebrew などで新しい bash を入れて PATH の先に置いてください）
- [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html)
- [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)（`session-manager-plugin`）
- 接続先のインスタンスが SSM のマネージドインスタンスになっていること（SSM Agent が動いていて、インスタンスプロファイルに `AmazonSSMManagedInstanceCore` 相当の権限があること）
- `-h` で別のホストへ転送する場合は、インスタンスからそのホストのポートへ到達できること（セキュリティグループなど）

### 必要な IAM 権限

実行するユーザー（ロール）には、少なくとも次の権限が必要です。

```json
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Effect": "Allow",
            "Action": "ssm:StartSession",
            "Resource": [
                "arn:aws:ec2:<region>:<account-id>:instance/<instance-id>",
                "arn:aws:ssm:<region>::document/AWS-StartPortForwardingSession",
                "arn:aws:ssm:<region>::document/AWS-StartPortForwardingSessionToRemoteHost"
            ]
        },
        {
            "Effect": "Allow",
            "Action": [
                "ssm:TerminateSession",
                "ssm:ResumeSession"
            ],
            "Resource": "arn:aws:ssm:*:*:session/${aws:userid}-*"
        }
    ]
}
```

`-h` を使わないなら `AWS-StartPortForwardingSessionToRemoteHost` は不要で、`-h` しか使わないなら `AWS-StartPortForwardingSession` は不要です。

## インストール

`ssm-fwd-exec.sh` を、拡張子なしの `ssm-fwd-exec` という名前で PATH の通ったディレクトリにコピーするか、シンボリックリンクを張ります。
このリポジトリでは `bin/ssm-fwd-exec` が `ssm-fwd-exec.sh` へのシンボリックリンクになっています。

## 使い方

```
ssm-fwd-exec -t <target> -p <remote-port> [-h <remote-host>] [-l <local-port>] [-e <VAR>]... [--] [command [args...]]
```

オプション:

- `-t <target>`（必須）
    - SSM の接続先インスタンス ID
- `-p <remote-port>`（必須）
    - 転送先のポート番号
- `-h <remote-host>`
    - 転送先のホスト。指定すると `AWS-StartPortForwardingSessionToRemoteHost` を使う
    - 省略するとインスタンス自身へ転送する（`AWS-StartPortForwardingSession`）
- `-l <local-port>`
    - 手元で listen するポート番号。省略すると 20000〜32767 の空きポートを自動で選ぶ（エフェメラルポートの範囲を避けるため）
    - 指定したポートが使用中ならエラーで終了する
- `-e <VAR>`
    - ローカルポート番号を入れる環境変数の名前。何度でも指定できる
- `--help`
    - ヘルプを表示する（`-h` はホストの指定に使うので、ヘルプはロングオプションのみ）

その他:

- 位置引数による接続先の指定はしません。すべてオプションで指定します
- オプションの後ろはすべて実行するコマンドとして扱います。`--` で区切ることもできます。コマンド側の `-u` などのオプションを誤って解釈することはありません
- コマンドを省略すると `$SHELL`（未設定なら `bash`）を起動し、シェルを抜けるとトンネルを閉じます
- コマンドには、常に `SSM_FWD_HOST=127.0.0.1` と `SSM_FWD_PORT=<ローカルポート>` を export します
- 接続情報（`ssm-fwd-exec: 127.0.0.1:<lport> -> <host>:<port>`）は stderr に 1 行だけ出します。stdout はコマンドの出力だけなので、パイプでつなげられます
- AWS のプロファイルとリージョンは `AWS_PROFILE` / `AWS_REGION` 環境変数で切り替えます。`aws-vault exec` などと組み合わせることもできます
- トンネルが開くのを待つ時間は 30 秒です。`SSM_FWD_WAIT_TIMEOUT` 環境変数（秒）で変えられます

### 終了コード

- コマンドを実行した場合は、コマンドの終了コードをそのまま返す（コマンドが Ctrl-C で終了した場合は 130 など）
- オプションの誤りは 2
- トンネルを開けなかった（ローカルポートが使用中、セッションの開始に失敗、タイムアウト）ときは 1。セッションの開始に失敗したときは aws コマンドの出力を stderr に出す
- コマンドの実行前に Ctrl-C を押したときは 130
- ツールが SIGTERM / SIGHUP を受け取ったときは、実行中のコマンドに同じシグナルを送って終了を待ち、トンネルを閉じて 143 / 129 を返す

### シグナルとプロセスの後始末

- `aws ssm start-session` は専用のプロセスグループで起動し、終了時にはグループごと SIGTERM を送ります。3 秒たっても残っていれば SIGKILL を送ります。そのため、`aws` の子プロセスの `session-manager-plugin` まで確実に終了します
- トンネルは端末のフォアグラウンドのプロセスグループに入っていないので、Ctrl-C はトンネルには届きません。コマンドの実行中の Ctrl-C はコマンドにだけ届くので、`mysql` や `psql` ではクエリのキャンセルだけが起き、ツールもトンネルも落ちません
- コマンドの実行中にツールが SIGTERM / SIGHUP を受け取ると、すぐにコマンドへ同じシグナルを送り、終了を待ってトンネルを閉じます

## 使用例

### MySQL（RDS など、インスタンスの先のホスト）

```sh
ssm-fwd-exec -t i-0123456789abcdef0 -p 3306 -h mydb.xxxx.ap-northeast-1.rds.amazonaws.com -e MYSQL_TCP_PORT -- \
    mysql --protocol=TCP -h 127.0.0.1 -u admin -p mydb
```

`mysql` はポート番号を `MYSQL_TCP_PORT` 環境変数から読むので、`-e MYSQL_TCP_PORT` を付けるだけで済みます。

ダンプをパイプで流すこともできます（接続情報は stderr に出るので、ダンプには混ざりません）。

```sh
ssm-fwd-exec -t i-0123456789abcdef0 -p 3306 -h mydb.xxxx.ap-northeast-1.rds.amazonaws.com -e MYSQL_TCP_PORT -- \
    mysqldump --protocol=TCP -h 127.0.0.1 -u admin -p mydb | gzip > mydb.sql.gz
```

### PostgreSQL

```sh
ssm-fwd-exec -t i-0123456789abcdef0 -p 5432 -h mypg.xxxx.ap-northeast-1.rds.amazonaws.com -e PGPORT -- \
    env PGHOST=127.0.0.1 psql -U postgres mydb
```

`psql` は `PGHOST` / `PGPORT` 環境変数を読みます。

### シェルを起動する

コマンドを省略すると `$SHELL` が起動します。シェルの中では `$SSM_FWD_PORT` でポート番号を参照でき、シェルを抜けるとトンネルが閉じます。

```sh
ssm-fwd-exec -t i-0123456789abcdef0 -p 3306 -h mydb.xxxx.ap-northeast-1.rds.amazonaws.com
# (シェルの中で)
mysql --protocol=TCP -h "$SSM_FWD_HOST" -P "$SSM_FWD_PORT" -u admin -p
exit
```

### インスタンス自身のポート

`-h` を省略すると、インスタンス自身のポートへ転送します。

```sh
ssm-fwd-exec -t i-0123456789abcdef0 -p 8080 -- sh -c 'curl -fsS "http://127.0.0.1:$SSM_FWD_PORT/health"'
```

### ローカルポートを固定する

```sh
ssm-fwd-exec -t i-0123456789abcdef0 -p 3306 -h mydb.xxxx.ap-northeast-1.rds.amazonaws.com -l 13306 -- \
    mysql --protocol=TCP -h 127.0.0.1 -P 13306 -u admin -p
```

### プロファイルとリージョンの切り替え

```sh
AWS_PROFILE=prod AWS_REGION=ap-northeast-1 ssm-fwd-exec -t i-0123456789abcdef0 -p 3306 -h mydb.example.internal -e MYSQL_TCP_PORT -- mysql --protocol=TCP -h 127.0.0.1 -u admin -p

aws-vault exec prod -- ssm-fwd-exec -t i-0123456789abcdef0 -p 3306 -h mydb.example.internal -e MYSQL_TCP_PORT -- mysql --protocol=TCP -h 127.0.0.1 -u admin -p
```

## 制限と注意

- 空きポートは `127.0.0.1:<port>` へ接続できるかどうかで判定しています（python3 などに依存しないため）。判定してから `session-manager-plugin` が listen するまでの間に、別のプロセスがそのポートを取ると、セッションの開始に失敗してエラーで終了します
- ポートが開いたかどうかは、`session-manager-plugin` が出力する `Waiting for connections` で判定しています。ポートへ実際に接続して確かめると、転送先（MySQL など）に空の接続が届いて aborted connect のカウントが増えてしまうためです
- `-h` に指定できるのは英数字と `.` `_` `:` `-` だけです

## テスト

[bats](https://github.com/bats-core/bats-core) と [ShellCheck](https://www.shellcheck.net/) を使います。結合テストでは `aws` をスタブ（`test/stub/aws.sh`）に差し替えるので、AWS への接続は不要です。スタブは `socat` でポートを listen するので、`socat` が必要です（無ければ結合テストはスキップします）。

```sh
make lint   # ShellCheck
make test   # bats
```

- `test/options.bats`: オプションのパースとバリデーション
- `test/tunnel.bats`: スタブを使った結合テスト（ポートの待ち合わせ、環境変数、終了コード、Ctrl-C と SIGTERM の扱い、終了後にプロセスが残らないこと）

## 実機での確認手順

実際の SSM での動作は、次の手順で確認します。`<instance-id>` は SSM で接続できるインスタンス、`<db-host>` はそのインスタンスから到達できる MySQL（または PostgreSQL）のホストに置き換えてください。
以下、プロセスが残っていないことの確認には、別の端末で次のコマンドを使います（何も表示されなければ OK）。

```sh
pgrep -fl 'session-manager-plugin|aws ssm start-session'
```

1. 前提の確認
    - `aws --version` が `aws-cli/2.x` であること
    - `session-manager-plugin --version` でバージョンが表示されること
    - `aws sts get-caller-identity` が意図したアカウントとロールを返すこと
2. インスタンス自身のポート（`-h` なし）
    - インスタンスで何かのポート（例: SSH の 22）が listen している状態で、`ssm-fwd-exec -t <instance-id> -p 22 -- bash -c 'head -c 20 < /dev/tcp/127.0.0.1/$SSM_FWD_PORT'` で `SSH-2.0-...` が表示されること
    - stderr に `ssm-fwd-exec: 127.0.0.1:<lport> -> <instance-id>:22` が 1 行だけ出ること
    - 終了後に `pgrep` で何も残っていないこと
3. リモートホスト（`-h`）と MySQL
    - `ssm-fwd-exec -t <instance-id> -p 3306 -h <db-host> -e MYSQL_TCP_PORT -- mysql --protocol=TCP -h 127.0.0.1 -u <user> -p -e 'select 1'` で `1` が表示されること
    - `ssm-fwd-exec -t <instance-id> -p 3306 -h <db-host> -e MYSQL_TCP_PORT -- mysql --protocol=TCP -h 127.0.0.1 -u <user> -p -N -e 'select 1' > out.txt` で、`out.txt` にクエリの結果だけが入る（接続情報が混ざらない）こと
4. 対話的なコマンドでの Ctrl-C
    - `ssm-fwd-exec -t <instance-id> -p 3306 -h <db-host> -e MYSQL_TCP_PORT -- mysql --protocol=TCP -h 127.0.0.1 -u <user> -p` で接続し、`select sleep(30);` の実行中に Ctrl-C を押す
    - クエリだけがキャンセルされ（`Query execution was interrupted`）、`select 1;` を続けて実行できること
    - `exit` で抜けたあと、`pgrep` で何も残っていないこと
    - PostgreSQL の場合は `psql` で `select pg_sleep(30);` を使って同じことを確かめる
5. 終了コード
    - `ssm-fwd-exec -t <instance-id> -p 22 -- sh -c 'exit 42'; echo $?` で `42` が表示されること
6. シェルの起動
    - `ssm-fwd-exec -t <instance-id> -p 3306 -h <db-host>` でシェルが起動し、`echo $SSM_FWD_HOST $SSM_FWD_PORT` でホストとポートが表示されること
    - シェルの中で Ctrl-C を押してもシェルもトンネルも落ちないこと
    - `exit` で抜けたあと、`pgrep` で何も残っていないこと
7. 異常系
    - 存在しないインスタンス ID（`-t i-00000000000000000`）で、aws のエラーメッセージが表示されて終了コードが 1 になること
    - 使用中のローカルポート（例: `nc -l 127.0.0.1 13306` を別の端末で動かしておき `-l 13306`）で、`local port 13306 is already in use` で終了コードが 1 になること
8. シグナルでの終了
    - `ssm-fwd-exec -t <instance-id> -p 22 -- sleep 300` を実行し、別の端末から `pkill -TERM -f '^bash .*ssm-fwd-exec'`（または `kill <ssm-fwd-exec の pid>`）を送る
    - 終了コードが 143 になり、`sleep` も含めて `pgrep` で何も残っていないこと
    - 端末（tmux のペインなど）ごと閉じた場合も、`pgrep` で何も残っていないこと

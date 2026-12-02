# 实测步骤：运维管理员 macadmin 和普通账户 macuser

在一台 Apple Silicon Mac mini 上，按顺序一步一步做。这里的每一步都还没有人在真机上完整做过，
所以它也是实测清单。

## 做之前先读

- 适用的机器：新的 Mac mini（完成 macOS 初始设置之后），或者已经有一个机主自己的管理员账户、
  但还没有用这套脚本部署过的 Mac mini。文中 `<机主管理员>` 指这台机器上原有的机主账户，做的
  时候换成它的真实账户名。
- 改动任何东西之前，先备份机主账户里重要的文件（例如 Time Machine）。
- 所有密码都由你自己在提示里输入，不要发到任何聊天里。
- 每一步写了：在哪个账户、输入什么（一步一条命令）、应当看到什么、要贴回什么。"贴回"就是把
  终端里的输出复制给运维。输出里没有密码。
- 两条入口命令（第 8 步和第 13 步）已经写在下面，是固定的：它们下载版本 `v3` 的部署包，
  先核对它的 SHA-256 是 `33dfe574c4d874220647d2ed412dd7a47da44405923f55836fd1234e701c0be3`，一致才解开运行，不一致就停下、什么都不运行。下载
  不需要登录，链接不会失效。每条命令是一整行，整行复制粘贴。
- 任何一步结果不对就停下，把输出贴回，先不要继续。

## 第一部分：两个新账户（在 `<机主管理员>` 里，用系统设置）

1. 账户 `<机主管理员>`。在「系统设置 > 用户与群组」新建账户 `macadmin`，类型「管理员」，设一个
   临时密码。
   应当看到：`macadmin` 显示"管理员"。贴回：无。
2. 账户 `<机主管理员>`。新建账户 `macuser`，类型「普通」，设一个初始密码（这是日常使用的账户的
   密码，交给使用的人，不写进任何文件或聊天）。
   应当看到：`macuser` 显示"普通"。贴回：无。

## 第二部分：运维账户（在 `macadmin` 里，机器旁登录）

3. 账户 `macadmin`。「系统设置 > 用户与群组」把 `macadmin` 的密码改掉，此后只有运维知道。
   应当看到：改好。贴回：无。
4. 账户 `macadmin`，打开「终端」：
   `id -Gn`
   应当看到：里面有 `admin`。贴回：输出。
5. 账户 `macadmin`：
   `sudo -v`
   应当看到：输入 `macadmin` 的新密码后没有报错。贴回：有报错时贴报错。
6. 账户 `macadmin`：
   `sysadminctl -secureTokenStatus macadmin`
   应当看到：`ENABLED`。贴回：输出。显示 `DISABLED` 时停下。
7. 账户 `macadmin`：
   `ls -ld /opt/homebrew`
   应当看到：`No such file or directory`（还没有 Homebrew，部署时安装并交给 `macuser`），或者
   一行属主信息。贴回：输出。属主是 `<机主管理员>` 时，先由机主决定是否把它交给 `macuser`
   （见第 9 步）。

## 第三部分：演练（在 `macadmin` 里，只检查不改动）

8. 粘贴下面这一整行（入口命令 1：系统部分演练）：

    ```
    MACSETUP_DRY_RUN=1 /bin/bash -c 'set -euo pipefail; u="https://github.com/jasontopia/macsetup/releases/download/v3/macsetup.tar.gz"; s="33dfe574c4d874220647d2ed412dd7a47da44405923f55836fd1234e701c0be3"; c="v3"; t="$HOME/macsetup"; d="$(mktemp -d)"; trap "rm -rf \"$d\"" EXIT; echo "==> 下载部署包 $c"; curl --proto "=https" --tlsv1.2 -fsSL "$u" -o "$d/bundle.tgz" || { echo "错误：下载失败，请检查网络后重试。"; exit 1; }; [ "$(shasum -a 256 "$d/bundle.tgz" | cut -d" " -f1)" = "$s" ] || { echo "错误：部署包完整性校验失败，已中止，没有执行任何内容。"; exit 1; }; mkdir "$d/src"; tar -xzf "$d/bundle.tgz" -C "$d/src" --strip-components 1; echo "$c" > "$d/src/.macsetup-commit"; rm -rf "$t.previous"; [ ! -e "$t" ] || mv "$t" "$t.previous"; mv "$d/src" "$t"; rm -rf "$t.previous"; "$t/bootstrap.sh"'
    ```

    应当看到：`==> 下载部署包 v3`；`[1/7]` 显示"运行部署的运维管理员账户：macadmin；用户账户
    （普通账户）：macuser"；还没装的部分显示"[演练] 将执行……"；结尾"演练结束，系统没有任何改动。"。
    `~/macsetup` 已经有了。贴回：全部输出。

## 第四部分：部署（在 `macadmin` 里）

9. 账户 `macadmin`：
   `~/macsetup/bootstrap.sh`
   第 7 步的属主是 `<机主管理员>` 并且机主同意交给 `macuser`，或者属主显示为一个数字（属于已经
   删除的账户）时，改用 `~/macsetup/bootstrap.sh --hand-over-homebrew`。机主不同意时用不带参数的
   这一条，之后 `macuser` 不能 `brew install`，验证会报一项 ✗。
   应当看到：问 `macadmin` 的密码；装好缺的部分；"Homebrew 已交给用户账户 macuser"；"这是首次部署"；
   "系统配置已激活"；监测程序装好（这时会提示"没有配置上传目标"，下一步配置）；结尾"验证通过。"和
   "系统部分部署完成。"。贴回：全部输出。
10. 账户 `macadmin`：配置监测记录的上传。每台机器都用同一个桶 `macsetup-records` 和同一个只能写这个
    桶的凭证；`<ACCOUNT_ID>` 连同尖括号换成运维给的账号 ID：
    `~/macsetup/monitor.sh configure --upload-endpoint https://<ACCOUNT_ID>.r2.cloudflarestorage.com --upload-bucket macsetup-records --upload-credential`
    依次出现"Access Key ID（输入时不显示）："和"Secret Access Key（输入时不显示）："，输入运维提供的
    这两个值（屏幕上不显示）；之后可能要输入 `macadmin` 的密码。这两个值只在提示里输入，不要写进
    任何文件、仓库或聊天。
    应当看到：列出当前设置（其中有 `UPLOAD_ENDPOINT=...` 和 `UPLOAD_BUCKET=macsetup-records`）、
    "上传凭证已保存在……（只有 root 能读，不显示内容）"，结尾"已保存。新设置从这一轮开始生效"。
    贴回：输出（里面没有密钥）。
11. 等大约 6 分钟（配置后会马上跑一轮，最慢等到下一轮），账户 `macadmin`：
    `cat /var/db/macsetup/monitor-status`
    应当看到：`upload=configured`；`last_upload_ok_epoch=` 后面有一串数字；`last_upload_error=` 后面
    是空的。贴回：输出。
    不是这样时：`upload=credential-missing` 说明凭证没有保存好，`upload=unset` 说明地址或
    桶名没有保存好，`last_upload_error=` 后面有内容说明上传被拒绝：核对账号 ID、桶名和凭证后重做
    第 10 步，再等 6 分钟；仍然不对就停下，把这一步的输出和 `~/macsetup/monitor.sh status` 的输出贴回。
12. 账户 `macadmin`：
    `~/macsetup/bootstrap.sh`
    应当看到：全部跳过，"新配置已经是当前系统，无需切换"，不问密码。贴回：最后二十行。

## 第五部分：用户部分（在 `macuser` 里）

13. 登录 `macuser`，打开「终端」，粘贴下面这一整行（入口命令 2：用户部分）：

    ```
    /bin/bash -c 'set -euo pipefail; u="https://github.com/jasontopia/macsetup/releases/download/v3/macsetup.tar.gz"; s="33dfe574c4d874220647d2ed412dd7a47da44405923f55836fd1234e701c0be3"; c="v3"; t="$HOME/macsetup"; d="$(mktemp -d)"; trap "rm -rf \"$d\"" EXIT; echo "==> 下载部署包 $c"; curl --proto "=https" --tlsv1.2 -fsSL "$u" -o "$d/bundle.tgz" || { echo "错误：下载失败，请检查网络后重试。"; exit 1; }; [ "$(shasum -a 256 "$d/bundle.tgz" | cut -d" " -f1)" = "$s" ] || { echo "错误：部署包完整性校验失败，已中止，没有执行任何内容。"; exit 1; }; mkdir "$d/src"; tar -xzf "$d/bundle.tgz" -C "$d/src" --strip-components 1; echo "$c" > "$d/src/.macsetup-commit"; rm -rf "$t.previous"; [ ! -e "$t" ] || mv "$t" "$t.previous"; mv "$d/src" "$t"; rm -rf "$t.previous"; "$t/user-setup.sh"'
    ```

    应当看到：不问任何密码；装好 Claude Code；结尾"验证通过。"和"用户账户部署完成"。贴回：全部输出。
14. 新开一个终端窗口：
    `claude --version; git --version; node --version; python3 --version; uv --version; brew --version`
    应当看到：六个版本号。贴回：输出。
15. `sudo -v`
    出现密码提示就按 Control-C，不要输入。应当看到：`macuser` 不能用 sudo。贴回：输出。
16. `brew install hello && hello && brew uninstall hello`
    应当看到：成功，不问密码。贴回：最后几行。
17. `npm install -g cowsay && cowsay ok && npm uninstall -g cowsay`
    应当看到：成功，不问密码。贴回：最后几行。
18. `uv venv /tmp/uvt && uv pip install --python /tmp/uvt six && rm -rf /tmp/uvt`
    应当看到：成功，不问密码。贴回：最后几行。
19. `claude update`
    应当看到：已是最新或升级成功，不问密码。贴回：输出。

## 第六部分：运维替 `macuser` 装软件包（在 `macadmin` 里）

20. `/opt/homebrew/bin/brew install hello`
    应当看到：**失败**（没有写权限，这是有意的）。贴回：最后几行。
21. `sudo -u macuser -H /opt/homebrew/bin/brew install hello`
    应当看到：成功。贴回：最后几行。
22. `ls -l /opt/homebrew/bin/hello`
    应当看到：属主 `macuser`。贴回：输出。然后在 `macuser` 里 `brew uninstall hello`。

## 第七部分：Docker Desktop（可选，运维手工装）

23. 在 `macadmin` 里从 Docker 官网下载 Apple 芯片版 `Docker.dmg` 到「下载」，然后：
    `sudo hdiutil attach ~/Downloads/Docker.dmg`
    贴回：输出。
24. `sudo /Volumes/Docker/Docker.app/Contents/MacOS/install --user=macuser`
    应当看到：安装完成（可能要几分钟）。贴回：最后几行。
25. `sudo hdiutil detach /Volumes/Docker`
    贴回：无。
26. 在 `macuser` 里打开 Docker Desktop，自己接受协议；然后终端：
    `docker run --rm hello-world`
    应当看到：不问管理员密码；"Hello from Docker!"。贴回：输出。

## 第八部分：UU远程 授权和自动登录

27. 在 `macuser` 的桌面里登录 UU远程，打开「允许本设备被控」「开机自动启动」「防止电脑休眠」。
    贴回：截图（不要放进任何仓库）。
28. 运维从另一台设备经 UU远程 进入 `macuser` 的桌面，在「系统设置 > 隐私与安全性」给 UU远程 打开
    「录屏与系统录音」和「辅助功能」。系统弹出授权对话框时，在对话框里输入 `macadmin` 的名字和
    密码（只在这个对话框里输入）。
    应当看到：两项都打开。贴回：结果。
29. 账户 `macadmin`：
    `fdesetup status`
    应当看到：`FileVault is Off.`。开着的话，自动登录开不了；是否关闭由机主在 `<机主管理员>` 里
    自己决定：关闭之后，任何能拿到这台机器的人都能读到磁盘上的数据。贴回：输出。
30. 账户 `macadmin`：
    `~/macsetup/auto-login.sh enable --dry-run`
    应当看到：三项 ✓（目标 `macuser`、FileVault 已关闭、7×24 设置生效）。贴回：输出。
31. 账户 `macadmin`（机器旁）：
    `~/macsetup/auto-login.sh enable`
    输入 `macuser` 确认，先输入 `macadmin` 的密码，再在系统工具提示里输入 `macuser` 的密码。
    应当看到："自动登录已开启"。贴回：输出（里面没有密码）。
32. 账户 `macadmin`：
    `~/macsetup/verify.sh`
    应当看到："重启后自动登录账户 macuser"，"验证通过。"。贴回：全部输出。
33. 账户 `macadmin`：在「用户与群组」里把 `macadmin` 的密码再改一次（第 28 步通过远程输入过）。
    贴回：无。

## 第九部分：重启和停电

34. 在 UU远程 会话里重启机器，之后没人碰机器；从另一台设备用 UU远程 连接，记下用时。
    应当看到：直接进入 `macuser` 的桌面，UU远程 自己启动，能连上能操作。贴回：用时和结果。
35. 第 34 步再做两次。贴回：三次的用时。
36. 在远程会话里，`macuser` 的终端：
    `~/macsetup/verify.sh`
    应当看到："验证通过。"。贴回：全部输出。
37. 确认没有部署在跑、没有系统更新在下载、机器闲置 2 分钟后，在现场拔掉电源线，等 60 秒插回，
    不按电源键。
    应当看到：机器自己开机，进入 `macuser`，UU远程 恢复在线。贴回：用时和结果。5 分钟没开机就按
    一次电源键，记下来，停下。
38. 账户 `macuser`（远程）：
    `sysctl -n kern.boottime`
    应当看到：开机时间就是插电的时间。贴回：输出。

## 出了问题怎么撤回（在 `macadmin` 里）

- 自动登录：`~/macsetup/auto-login.sh disable`
- 7×24 设置：`~/macsetup/rollback.sh --settings`
- 系统配置：`~/macsetup/rollback.sh`（首次部署没有可回退的配置时会说明）
- Homebrew 的属主不会自动改回。
- 彻底移除 Nix：`sudo /nix/nix-installer uninstall`

## 还没有验证的（全部都是）

上面每一步都没有在真机上完整做过。特别是：空白机上一条命令装好全部；Homebrew 交给 `macuser`
之后两个账户各自的 `brew`；普通账户下的 npm、uv、Claude Code 升级、Docker；运维远程输入密码完成
两项授权；重启和停电后自动恢复。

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
- 两条入口命令（第 8 步和第 13 步）已经写在下面，是固定的：它们下载版本 `v4` 的部署包，
  先核对它的 SHA-256 是 `1aefea95fb774d0082aeaef5086f121f13e266ba731ce8fd46ec9b64a4526d76`，一致才解开运行，不一致就停下、什么都不运行。下载
  不需要登录，链接不会失效。每条命令是一整行，整行复制粘贴。
- 不给 `/bin/bash`（监测程序以它运行）"完全磁盘访问权限"。没有这个权限时，macOS 不让监测程序看桌面、
  文稿、下载这些受保护的文件夹，它每小时就不数 `macuser` 主目录里改动过的文件个数，记录里这一项写
  `unknown`，不写一个不全的数。
- 任何一步结果不对就停下，把输出贴回，先不要继续。
- 机器在外地、只能经远程桌面操作，部署包要从运维的电脑传过去时，按文末「附：部署包经远程传过去」做。

## 第一部分：两个新账户（在 `<机主管理员>` 里，用系统设置）

1. 账户 `<机主管理员>`。在「系统设置 > 用户与群组」新建账户 `macadmin`，类型「管理员」，设一个
   临时密码。
   应当看到：`macadmin` 显示"管理员"。贴回：无。
2. 账户 `<机主管理员>`。新建账户 `macuser`，类型「普通」，设一个初始密码（这是日常使用的账户的
   密码，交给使用的人，不写进任何文件或聊天）。
   应当看到：`macuser` 显示"普通"。贴回：无。

系统设置新建不了账户时（点"添加用户"后没有反应或报错），改在 `<机主管理员>` 的「终端」里用 macOS 自带的
`sysadminctl` 新建。命令里不写密码：`-password -` 让它在提示里问，输入时屏幕上不显示，也不会留在命令历史里。
不要把密码写进命令。

- 新建 `macadmin`（管理员）。先问 `<机主管理员>` 的密码（sudo），再问 `macadmin` 的临时密码：
  `sudo sysadminctl -addUser macadmin -fullName macadmin -password - -admin`
- 新建 `macuser`（普通账户，没有 `-admin`）。密码按第 2 步：
  `sudo sysadminctl -addUser macuser -fullName macuser -password -`
- 核对类型：
  `id -Gn macadmin; id -Gn macuser`
  应当看到：第一行里有 `admin`，第二行里没有。贴回：输出。
- 查看 `macadmin` 的安全令牌（用命令新建的管理员可能没有）：
  `sysadminctl -secureTokenStatus macadmin`
  显示 `ENABLED` 就完成了。显示 `DISABLED` 时，由机主授予（机主输入自己的密码，`macadmin` 的密码由知道它的人输入，
  提示里写着是哪个账户的密码）：
  `sysadminctl -secureTokenOn macadmin -password - -adminUser <机主管理员> -adminPassword -`
  再运行一次上一条，应当看到：`ENABLED`。贴回：两次查看的输出。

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
   应当看到：`ENABLED`。贴回：输出。显示 `DISABLED` 时，按第一部分末尾那段的最后一项，由机主用
   `sysadminctl -secureTokenOn` 授予（`macadmin` 的新密码由运维输入），再做这一步；仍然是 `DISABLED` 就停下。
7. 账户 `macadmin`：
   `ls -ld /opt/homebrew`
   应当看到：`No such file or directory`（还没有 Homebrew，部署时安装并交给 `macuser`），或者
   一行属主信息。贴回：输出。属主是 `<机主管理员>` 时，先由机主决定是否把它交给 `macuser`
   （见第 9 步）。

## 第三部分：演练（在 `macadmin` 里，只检查不改动）

8. 粘贴下面这一整行（入口命令 1：系统部分演练）：

    ```
    MACSETUP_DRY_RUN=1 /bin/bash -c 'set -euo pipefail; u="https://github.com/jasontopia/macsetup/releases/download/v4/macsetup.tar.gz"; s="1aefea95fb774d0082aeaef5086f121f13e266ba731ce8fd46ec9b64a4526d76"; c="v4"; t="$HOME/macsetup"; d="$(mktemp -d)"; trap "rm -rf \"$d\"" EXIT; echo "==> 下载部署包 $c"; curl --proto "=https" --tlsv1.2 -fsSL "$u" -o "$d/bundle.tgz" || { echo "错误：下载失败，请检查网络后重试。"; exit 1; }; [ "$(shasum -a 256 "$d/bundle.tgz" | cut -d" " -f1)" = "$s" ] || { echo "错误：部署包完整性校验失败，已中止，没有执行任何内容。"; exit 1; }; mkdir "$d/src"; tar -xzf "$d/bundle.tgz" -C "$d/src" --strip-components 1; echo "$c" > "$d/src/.macsetup-commit"; rm -rf "$t.previous"; [ ! -e "$t" ] || mv "$t" "$t.previous"; mv "$d/src" "$t"; rm -rf "$t.previous"; "$t/bootstrap.sh"'
    ```

    应当看到：`==> 下载部署包 v4`；`[1/8]` 显示"运行部署的运维管理员账户：macadmin；用户账户
    （普通账户）：macuser"；"运维公钥：0 把。没有给出 --ops-keys……"（第 43 步才给出运维公钥；那时用
    `--ops-keys <文件>` 演练，这一行写出文件里有几把）；还没装的部分显示"[演练] 将执行……"；结尾"演练结束，系统没有任何改动。"。
    `~/macsetup` 已经有了。贴回：全部输出。

## 第四部分：部署（在 `macadmin` 里）

9. 账户 `macadmin`：
   `~/macsetup/bootstrap.sh`
   第 7 步的属主是 `<机主管理员>` 并且机主同意交给 `macuser`，或者属主显示为一个数字（属于已经
   删除的账户）时，改用 `~/macsetup/bootstrap.sh --hand-over-homebrew`。机主不同意时用不带参数的
   这一条，之后 `macuser` 不能 `brew install`，验证会报一项 ✗。
   应当看到：问 `macadmin` 的密码；装好缺的部分；"Homebrew 已交给用户账户 macuser"；"这是首次部署"；
   "系统配置已激活"；监测程序装好（这时会提示"没有配置上传目标"，下一步配置）；`[7/8]` 装好 Claude 桌面版
   （"Claude 桌面版 <版本>：/Applications/Claude.app（没有打开它，也没有登录任何账户）"和"用户账户 macuser
   能让它自己更新，不需要管理员密码"，下载约 420 MB）；结尾"验证通过。"和"系统部分部署完成。"。
   不要打开 Claude 桌面版，也不要登录：由使用者自己登录。贴回：全部输出。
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

13. 登录 `macuser`（第一次登录，先点完欢迎设置画面，见下），打开「终端」，粘贴下面这一整行（入口命令 2：用户部分）：

    ```
    /bin/bash -c 'set -euo pipefail; u="https://github.com/jasontopia/macsetup/releases/download/v4/macsetup.tar.gz"; s="1aefea95fb774d0082aeaef5086f121f13e266ba731ce8fd46ec9b64a4526d76"; c="v4"; t="$HOME/macsetup"; d="$(mktemp -d)"; trap "rm -rf \"$d\"" EXIT; echo "==> 下载部署包 $c"; curl --proto "=https" --tlsv1.2 -fsSL "$u" -o "$d/bundle.tgz" || { echo "错误：下载失败，请检查网络后重试。"; exit 1; }; [ "$(shasum -a 256 "$d/bundle.tgz" | cut -d" " -f1)" = "$s" ] || { echo "错误：部署包完整性校验失败，已中止，没有执行任何内容。"; exit 1; }; mkdir "$d/src"; tar -xzf "$d/bundle.tgz" -C "$d/src" --strip-components 1; echo "$c" > "$d/src/.macsetup-commit"; rm -rf "$t.previous"; [ ! -e "$t" ] || mv "$t" "$t.previous"; mv "$d/src" "$t"; rm -rf "$t.previous"; "$t/user-setup.sh"'
    ```

    `macuser` 第一次登录时，macOS 先显示欢迎设置画面：一页一页点完（不登录 Apple 账户，「以后设置」；不打开定位、
    分析、Siri 和屏幕使用时间这类可选项）。点完之前，它的桌面和 UU远程 都不会启动，开机自动登录也会先停在这里
    （测试中的 F-21）；部署没有办法替人点完。

    `macuser` 的桌面里任何时候弹出「找不到钥匙串」（Keychain Not Found）时（测试机上的 F-10，原因还没有查清），
    先不要点，截图贴回，在终端里运行
    `security list-keychains -d user; security default-keychain -d user; security login-keychain; ls -la ~/Library/Keychains`
    把输出贴回，然后点「重设为默认」（Reset To Defaults）。
    应当看到：不问任何密码；装好 Claude Code；验证里有"本账户的默认钥匙串在"，"Claude 桌面版 <版本> 已安装在 /Applications，由
    Anthropic（开发者团队 Q6L2SF6YDW）签名"和"用户账户 macuser 能让 Claude 桌面版自己更新，不需要管理员密码"；
    结尾"验证通过。"、"用户账户部署完成。"、"接下来新开一个终端窗口（⌘N）……"和"Claude 桌面版在「应用程序」里"。不要打开 Claude 桌面版，也不要
    登录：由使用者自己登录。贴回：全部输出。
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

27. 在 `macuser` 的桌面里登录 UU远程，打开四个开关：它的设置「安全」里的「允许本设备被控」（关着时从别的设备连不上，
    别的开关都开着也一样），「允许控制」「开机自动启动」「防止电脑休眠」。
    贴回：截图（不要放进任何仓库）。
28. 运维从另一台设备经 UU远程 进入 `macuser` 的桌面，在「系统设置 > 隐私与安全性」给 UU远程 打开
    「录屏与系统录音」（Screen & System Audio Recording）和「辅助功能」；macOS 27 上「辅助功能」的这一项在
    「设备控制与数据访问」（Device Control and Data Access）里。系统弹出授权对话框时，在对话框里输入 `macadmin` 的名字和
    密码（只在这个对话框里输入）。
    应当看到：两项都打开。贴回：结果。
29. 账户 `macadmin`：
    `fdesetup status`
    应当看到：`FileVault is Off.`。开着的话，自动登录开不了；是否关闭由机主在 `<机主管理员>` 里
    自己决定：关闭之后，任何能拿到这台机器的人都能读到磁盘上的数据。贴回：输出。
30. 账户 `macadmin`：
    `~/macsetup/auto-login.sh enable --dry-run`
    这一步和下一步都在 `macadmin` 自己的桌面里打开「终端」做：在机器旁登录 `macadmin`，或经 UU远程 在登录窗口
    切换到 `macadmin`。不要在 `macuser` 或机主的终端里用 `su` 切换到 `macadmin`，也不要经 SSH：那样系统工具保存
    不了自动登录的密码（报 `SACSetAutoLoginPassword error:22`），脚本会直接拒绝，什么都不改。
    UU远程 在 `macadmin` 的桌面里自己打开时，在它的菜单里退出它。登录过 `macadmin` 的桌面之后，到第 34 步重启之前，
    `macuser` 里的 UU远程 可能无法被控；那时第 34 步的重启改在 `macadmin` 的终端里用 `sudo shutdown -r now` 做。
    这是交付前唯一一次在两个账户之间切换，第 34 步的重启让 UU远程 回来；交付之后不要这样切换（第十部分的规则）。
    应当看到：三项 ✓（目标 `macuser`、FileVault 已关闭、7×24 设置生效）。贴回：输出。
31. 账户 `macadmin`（机器旁）：
    `~/macsetup/auto-login.sh enable`
    输入 `macuser` 确认，先输入 `macadmin` 的密码，再在系统工具提示里输入 `macuser` 的密码。
    报这个终端"不在 macadmin 自己的桌面登录会话里"或"不在任何桌面登录会话里"时：按上一步说的，登录
    `macadmin` 自己的桌面后重做这一步。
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
    其中要有"「自动安装 macOS 更新」的开关已关闭，部署写入之后经过重启仍然关闭"。这一项是 ✗（开关在重启后又
    打开了）时：由运维经 UU远程 在 `macuser` 的桌面里打开「系统设置 > 通用 > 软件更新」，点「自动更新」旁边的 ⓘ，
    关闭「安装 macOS 更新」（系统弹出授权对话框时，只在对话框里输入 `macadmin` 的名字和密码）。然后再运行
    `~/macsetup/verify.sh`，下一次重启之后再运行一次，这一项都应当是 ✓，两次的输出都贴回。远程输入过
    `macadmin` 的密码，所以之后像第八部分最后一步那样，把它再改一次。
    应当看到："验证通过。"。贴回：全部输出。
37. 确认没有部署在跑、没有系统更新在下载、机器闲置 2 分钟后，在现场拔掉电源线，等 60 秒插回，
    不按电源键。
    应当看到：机器自己开机，进入 `macuser`，UU远程 恢复在线。贴回：用时和结果。5 分钟没开机就按
    一次电源键，记下来，停下。
38. 账户 `macuser`（远程）：
    `sysctl -n kern.boottime`
    应当看到：开机时间就是插电的时间。贴回：输出。

## 第十部分：运维网络、屏幕共享和 SSH（交付给使用者时）

第 9 步已经装好 Tailscale：它作为系统服务开机就运行，还没有登录任何 Tailscale 网络。交付时由运维把本机登录到
运维自己的 Tailscale 网络（下面叫"运维网络"），之后本机一直留在这个网络里，不退出登录。运维经这个网络用
macOS 自带的「屏幕共享」进入桌面，这是 UU远程 之外的后备通道：登录窗口、锁屏和系统更新之后的设置画面也能连。
本部分只写本机登录运维网络的做法；另一种网络做法只写在运维内部手册里。

新交付的 Mac 在运维网络里都带一个交付标签（下面写作 `tag:<mac-tag>`，名字由运维定，只定一次）。带标签的机器
照样能共享给别的账号（2026-12-12 在测试机上试过）。已经交付的机器保持原样：不补标签，也不用重新接入。

第 9 步已经打开两样东西：
- 「屏幕共享」，「仅这些用户」只有 `macadmin` 和 `macuser`，不接受单独的 VNC 密码；UU远程 的后台代理在
  `macadmin` 里关闭。只靠这一项不够：UU远程 本身在 `macadmin` 的桌面里打开时，会让 `macuser` 里的 UU远程
  无法被控，退出登录也不会恢复，直到重启；它还会把后台代理的设置改回来。所以第 44 步要在 `macadmin` 的桌面
  里关掉 UU远程 自己的「开机自动启动」，关掉之后运维就可以用 `macadmin` 的桌面（见下面的规则）。
- 「远程登录」（SSH），只能用密钥登录，不能用密码：`macuser` 用使用者自己的密钥（第 45 步）；`macadmin` 只给
  运维用，只能从运维网络连，只认运维的公钥（第 43 步给出，`macadmin` 自己的 `~/.ssh/authorized_keys` 不起作用）；
  机主的账户不能通过 SSH 登录。

这一部分可以经 UU远程 在 `macadmin` 的终端里做。部署包经远程传过去时（文末附录），第 39 到 43 步可以用
`~/macsetup/deliver.sh` 一条命令做完（附录最后一项）。在部署用的那个终端窗口里，`tailscale` 这个命令名还找不到
（窗口是在装好它之前打开的）：下面写的都是完整路径 `/run/current-system/sw/bin/tailscale`；新开的窗口里两种都行。
下面的命令只用英文字符，经屏幕共享窗口粘贴也不会出错；
`<machine-id>` 换成这台机器的编号（第 9 步输出里的机器编号），`<ops-network>` 换成运维网络的名字（运维网络
管理页面「DNS」里的 `xxxx.ts.net`）。这两个值只在命令里输入，不写进任何仓库或聊天。

### 运维网络（只做一次，不在这台 Mac 上）

- 运维网络的访问规则（管理页面「Access controls」）只放行下面这些，其余全部拒绝。默认做法（运维人数少时）：
  运维自己的电脑留在运维自己的 Tailscale 网络里，每台 Mac 共享给运维的账号，由规则点名这个账号：
  ```
  "tagOwners": {"tag:<mac-tag>": ["autogroup:admin"]},
  "grants": [
    {"src": ["<ops-account>"], "dst": ["tag:<mac-tag>", "autogroup:member"], "ip": ["tcp:22", "tcp:5900"]},
    {"src": ["autogroup:shared"], "dst": ["tag:<mac-tag>", "autogroup:member"], "ip": ["tcp:22"]}
  ]
  ```
  `<ops-account>` 换成运维登录自己的 Tailscale 用的账号；有几位运维就写几个。第二行让共享给使用者的人只能用
  SSH（22），不能用屏幕共享（5900）。`tagOwners` 那一行定义交付标签；带标签的机器不算 `autogroup:member`，
  所以两条规则都要列出标签，`autogroup:member` 留着给以前交付、不带标签的机器。先保存这份规则，再给机器
  加标签或用带标签的密钥接入。
- 另一种做法：运维的电脑直接加入运维网络，带标签 `tag:ops`（`tagOwners` 里再加一项 `"tag:ops": [...]`），
  第一行的 `src` 改成 `["tag:ops"]`，这时不需要把 Mac 共享给运维。
- 删掉默认的"全部放行"规则，否则上面的限制不起作用。
- 经共享访问的 Mac（默认做法）短名字解析不到（2026-12-12 在测试机上试过）：下面命令和 `vnc://` 地址里的
  `<machine-id>` 换成完整名字 `<machine-id>.xxxx.ts.net`，或运维的 Tailscale 里显示的这台的地址。

### 交付时（每台 Mac）

39. 账户 `macadmin`：
    `/run/current-system/sw/bin/tailscale status`
    应当看到：`Logged out.`（还没有登录）。贴回：输出。
40. 账户 `macadmin`，记下运维网络的名字（只做比较，不出现在任何记录或输出里）：
    `~/macsetup/monitor.sh configure --ops-network <ops-network>`
    应当看到：配置已保存。贴回：输出。
41. 账户 `macadmin`：
    `sudo /run/current-system/sw/bin/tailscale up --hostname=<machine-id> --ssh=false --advertise-exit-node=false --advertise-routes= --accept-routes=false --timeout=15m`
    应当看到：一行 `https://login.tailscale.com/a/...` 的登录链接。运维在自己的电脑上打开它，用运维网络的
    管理员身份登录、批准这台设备；批准后命令自己结束。15 分钟内没有批准，命令会停下，重做这一步。
    不要加 `--operator`（加了之后 `macuser` 就能改 Tailscale 的设置），不要加 `--ssh`。交付标签不在这条
    命令里给，在下一步的管理页面里加。
    贴回：命令结束后的最后几行，去掉登录链接。
42. 运维在运维网络的管理页面「Machines」里找到 `<machine-id>`：
    - 确认它带着交付标签 `tag:<mac-tag>`：用带标签的认证密钥接入的已经带着；用登录链接接入的，在这台机器的
      菜单里用「Edit ACL tags」加上；
    - 确认它显示「Expiry disabled」，不是的话点「Disable key expiry」，让它一直有效（不关的话几个月后本机会
      掉出网络）；
    - 默认做法时，「Share」给每一位运维的账号，运维在自己的 Tailscale 里接受。
    应当看到：这台机器带着交付标签，显示「Expiry disabled」。贴回：无。
43. 运维的 SSH 公钥：每位运维在自己的电脑上生成一对密钥（私钥不离开那台电脑），把公钥（`.pub` 文件里以
    `ssh-ed25519` 开头的一行；公钥不是密码，可以发）交给做这一步的人。账户 `macadmin`，把每位运维的公钥各占
    一行放进一个文件，例如 `/Users/Shared/ops-keys.pub`，然后：
    `~/macsetup/bootstrap.sh --ops-keys /Users/Shared/ops-keys.pub && sudo rm -f /Users/Shared/ops-keys.pub`
    （共享文件夹里的文件只有它的属主能删；文件是别的账户放进去的，所以用 `sudo`。）
    这个文件给出的就是全部运维公钥：以后加人、换钥匙或去掉某个人，都把全部公钥重新放进一个文件，再这样运行一次
    （公钥变了属于有意改变系统，部署会被安全检查拦下，确认拦下的只有 `etc-macadmin` 这一项后，在命令前面加
    `MACSETUP_ALLOW_SYSTEM_CHANGES=1 ` 再运行）。公钥只放在这台 Mac 的系统配置里，不进任何仓库。
    然后：
    `~/macsetup/verify.sh`
    应当看到："运维能经 SSH 登录运维管理员账户 macadmin：<几> 把运维公钥，每把只能从运维网络用"，"Tailscale 在
    运维网络里，正在运行"，「检查屏幕共享」一段各项都是 ✓，"验证通过。"。运维在自己的电脑上（经运维网络）：
    `ssh macadmin@<machine-id> 'id -un'`
    应当看到：不问密码，输出 `macadmin`。贴回：「检查 Tailscale 和 SSH」和「检查屏幕共享」两段、`ssh` 的输出。
    已经部署过的机器升级到这一版时（README「升级」），部署刚结束 `tailscale status` 可能还报"failed to set the
    DNS configuration"：正在运行的 tailscaled 不会自己再试，重新启动后才消失。测试过的做法是重启整台机器
    （`sudo shutdown -r now`；只重启 tailscaled 没有测试过）。重启之后再看：
    `/run/current-system/sw/bin/tailscale status --json | grep -A3 '"Health"'`
    应当看到：没有那条警告。贴回：这条命令的输出。
44. 在使用者开始用之前做，每台 Mac 一次。先由人在本机一个管理员账户的桌面里（例如经 UU远程 打开的那个），
    「系统设置 > 通用 > 共享」里把「屏幕共享」关掉，等几秒再打开（看到它已经打开也要这样做一次）：部署用命令打开的
    屏幕共享，在从没有人在「系统设置」里打开过它的 Mac 上会拒绝每一次连接（报 not permitted ... Disable and re-enable，
    测试中的 F-20），`./verify.sh` 这时只能提示，直到监测程序看到第一次成功的登录。然后运维在自己的电脑上，经 Tailscale 用「屏幕共享」（访达「前往 >
    连接服务器」，`vnc://<machine-id>`）连这台 Mac，以 `macadmin` 登录，选「以自己的身份登录」，进入 `macadmin`
    自己的桌面。在这个桌面里：
    - UU远程 自己打开了（或在「应用程序」里打开它）：在它的设置里关闭「开机自动启动」，不要在这里登录
      UU 账号，然后在它的菜单里退出 UU远程；
    - 从苹果菜单「退出登录」；
    - 账户 `macadmin`（SSH）：`~/macsetup/uu-ops-off.sh`。UU远程 第一次在这个桌面里自己打开时，会把部署关掉的后台代理
      重新打开（测试中的 F-19）；这条命令把它再关掉，并停下正在运行的那一个；
    - 重启这台 Mac 一次（经 UU远程 进入 `macuser` 的桌面重启；连不上时在 `macadmin` 的终端里
      `sudo shutdown -r now`）。
    这个开关脚本读不到。这时起到重启完成，`macuser` 里的 UU远程 可能无法被控，属正常。重启后不碰机器，从另一台
    设备用 UU远程 连接。
    应当看到：屏幕共享能进入 `macadmin` 的桌面；重启后 UU远程 直接连上 `macuser` 的桌面；账户 `macadmin` 再运行
    `~/macsetup/verify.sh`，「检查屏幕共享」里有"UU远程 的后台代理在运维管理员账户 macadmin 里是关闭的"和
    "UU远程 没有在运维管理员账户 macadmin 的桌面里运行"两个 ✓。贴回：这两行和 UU远程 是否连上。
45. 使用者要用 SSH 时，把自己的 SSH 公钥（一行，以 `ssh-ed25519` 或 `ssh-rsa` 开头，文件名以 `.pub` 结尾；
    公钥不是密码，可以发）交给运维。账户 `macuser`（UU远程 进入桌面，打开「终端」），`<public-key>` 换成那一整行：
    `mkdir -p ~/.ssh && chmod 700 ~/.ssh && printf '%s\n' '<public-key>' >>~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys`
    应当看到：没有输出。然后 `~/macsetup/verify.sh` 里有"SSH 登录用的公钥：1 把"。贴回：这一行。
46. 使用者自己有 Tailscale、想从自己的网络连这台 Mac 时：运维在运维网络的管理页面里把这台机器「Share」给
    使用者的账号，使用者在自己的 Tailscale 里接受。按上面的规则，使用者只能用 SSH，不能用屏幕共享。
    使用者在自己的电脑上：
    `ssh macuser@<machine-id>`
    应当看到：不问密码，直接进入 `macuser` 的终端。贴回：结果（不要贴私钥）。
47. 交给机主的说明里加上这两条：
    「请不要在"共享"里关闭"远程登录"和"屏幕共享"，也不要退出或关闭本机的 Tailscale 网络服务。」
    「请不要自己开始 macOS 的大版本升级（例如从一个版本号升到下一个），由运维安排。」
    交给使用者的说明里加上这两句：
    「维护人员可能会为了维护连接这台电脑的桌面。」
    「请不要在这台电脑上开始 macOS 升级（"系统设置 > 通用 > 软件更新"里的"立即升级"），升级由维护人员安排。」
    贴回：无。

交付当天的监测告警（docs/monitoring.md）里，这几条是预期的：`component_changed`（部署改了系统）；`component_failed`，
`check` 是 `claude`，只在用户部分装好 Claude Code 之前出现、之后解除（新版本的监测程序在 Claude Code 出现过一次之前不报它）；
`setup_assistant`，只在 `macuser` 第一次登录的欢迎设置画面开着超过 10 分钟时出现，点完之后解除。其余的告警都要查。

### 运维怎样进这台 Mac（规则）

- **平时的维护在 `macadmin` 的命令行里做**：运维在自己的电脑上经运维网络 `ssh macadmin@<machine-id>`，用自己的
  运维密钥（第 43 步），不用密码。要 `sudo` 时输入 `macadmin` 的密码。
- **要看使用者的桌面**（`macuser` 的桌面卡住、UU远程 连不上时）：用屏幕共享以 `macuser` 登录，输入 `macuser` 的
  登录密码，进入的就是 `macuser` 自己的桌面，和 UU远程 里看到的是同一个。使用者改过密码时，连接时选
  「请求权限」（Ask for Permission），由使用者在屏幕上同意。
- **`macadmin` 的桌面在第 44 步之后可以用**：屏幕共享以 `macadmin` 登录，选「以自己的身份登录」。用完从苹果
  菜单「退出登录」，**不要只关掉屏幕共享窗口**：留着的 `macadmin` 桌面几小时后可能再也解不开锁。`./verify.sh`
  在那个桌面还登录着时提示。在那里不要打开 UU远程。
- **只有告警时才重启**：UU远程 本身（或它的 UURemoteServer）在 `macadmin` 的桌面里运行时，`macuser` 的 UU远程
  不能被控，退出登录也不会恢复。这时 `./verify.sh` 报 ✗，监测告警 `uu_in_ops_desktop`，退出登录之后告警
  `uu_restart_needed`。先告诉机主；在那个桌面里关闭 UU远程 自己的「开机自动启动」并退出它，退出登录，重启这台
  Mac（这时 UU远程 进不了 `macuser`，在 `macadmin` 的终端里 `sudo shutdown -r now`），之后再交还给使用者。只有 UU远程 的
  后台代理在那里运行时不影响 `macuser`，`./verify.sh` 只提示，监测不告警。
- **不要快速切换用户**：不要从菜单栏、控制中心或登录窗口在 `macuser` 和 `macadmin` 之间切换（经 UU远程 也不
  要）。切换之后 `macuser` 里的 UU远程 不会跟着回来，直到重启（测试机上的 F-8）。要用 `macadmin` 的命令行，用 SSH；
  要用 `macadmin` 的桌面，用屏幕共享「以自己的身份登录」，用完退出登录；在机器旁只能登录 `macadmin` 时，用完
  退出登录并重启一次。
- 屏幕共享窗口里粘贴的命令只用英文字符。
- **`macadmin` 的桌面卡住、解不开锁时**（屏幕共享以 `macadmin` 连上后一直转圈，测试机上的 F-11）：关掉屏幕共享
  窗口，经 SSH 把这个桌面退出登录，SSH 本身不受影响：
  `ssh -t macadmin@<machine-id>`
  `ioreg -n Root -d1 -a | plutil -extract IOConsoleUsers xml1 -o - - | grep -A1 -E 'SessionUserNameKey|SessionOnConsoleKey'`
  `sudo launchctl bootout gui/$(id -u); launchctl print gui/$(id -u) >/dev/null 2>&1 || echo logged-out`
  第一条列出每个桌面会话的账户和它是不是在屏幕前（`kCGSSessionOnConsoleKey` 下面是 `<true/>` 的那个）；在屏幕前的是 `macuser`，
  或者没有一个在屏幕前时，`macadmin` 的桌面在后台，退出它不影响 `macuser`。不要看 `/dev/console` 的属主：新的 Mac 上
  `macuser` 在屏幕前时它也显示 `root`。应当看到：
  最后一行 `logged-out`。之后屏幕共享以 `macadmin` 重新连，从登录开始。连 SSH 也进不去时，只能重启本机（经 UU远程
  或在机器旁）。

### 换使用者或停止使用时

48. 运维在运维网络的管理页面里，撤回这台机器给上一位使用者的共享（「Share」里删除他的账号）。**不要退出
    Tailscale 登录**：本机要一直留在运维网络里。账户 `macadmin`：
    `sudo rm -f /Users/macuser/.ssh/authorized_keys && ~/macsetup/verify.sh`
    应当看到："Tailscale 在运维网络里，正在运行"，"验证通过。"。上一位使用者的电脑上 `ssh macuser@<machine-id>`
    应当连不上。新的使用者从第 45 步开始。贴回：输出。

### macOS 升级之后

标准账户 `macuser` 自己就能在「软件更新」里开始 macOS 的升级，大版本也一样（测试机上的 F-13）。没有设备管理
（MDM）时，本机的设置挡不住它，所以交给使用者的说明里写明不要升级（第 47 步），监测程序在版本或构建号一变时
告警 `component_changed`（`check` 是 `os`）。升级之后，自动登录进入的 `macuser` 桌面会先停在 macOS 自己的设置
画面（设置助理），点完之前，`macuser` 的桌面和里面的 UU远程 都不会启动（F-14）。没有设备管理时，没有受支持的
办法提前跳过这些画面。监测程序在它停留 10 分钟后告警 `setup_assistant`，`./verify.sh` 报 ✗。这时：

49. 运维在自己的电脑上经 Tailscale 用屏幕共享连这台 Mac，以 `macuser` 登录（输入 `macuser` 的登录密码），
    进入的就是停在设置画面的 `macuser` 桌面。按屏幕把设置画面一页一页点完：
    不登录 Apple 账户（「以后设置」），不打开定位、分析、Siri 和屏幕使用时间这类可选项。
    应当看到：进入 `macuser` 的桌面，UU远程 自己启动、能连上。
50. 账户 `macadmin`（SSH）：
    `~/macsetup/verify.sh`
    应当看到：没有"停在 macOS 的设置画面"那一项 ✗；"验证通过。"。监测的 `setup_assistant` 告警在下一轮解除。
    贴回：全部输出，和升级前后的 `sw_vers`。

## 附：部署包经远程传过去

入口命令自己下载部署包并核对。机器在外地、只能经远程桌面操作（不能隔空投送），部署包 `macsetup.tar.gz`
要从运维的电脑传过去时，按下面做，用它代替第 8 步的入口命令 1 和用户部分的入口命令 2。

- 运维在自己的电脑上，发送之前记下两个校验值。远程软件收到 `.tar.gz` 时可能自动解压，变成 `macsetup.tar`，
  那时要比第二个：
  `shasum -a 256 macsetup.tar.gz; gunzip -c macsetup.tar.gz | shasum -a 256`
  是版本 `v4` 的部署包时，第一个应当是 `1aefea95fb774d0082aeaef5086f121f13e266ba731ce8fd46ec9b64a4526d76`。
- 用远程软件的文件传输发过去。文件落在远程会话所在账户（例如 `<机主管理员>`）的「下载」里，名字是
  `macsetup.tar.gz` 或 `macsetup.tar`。在那个账户的「终端」里，把它移到每个账户都能读的共享文件夹：
  `mv ~/Downloads/macsetup.tar* /Users/Shared/ && chmod 644 /Users/Shared/macsetup.tar* && ls -l /Users/Shared/macsetup.tar*`
  应当看到：只有一个文件。
- 账户 `macadmin`，核对：
  `shasum -a 256 /Users/Shared/macsetup.tar*`
  应当看到：文件是 `macsetup.tar.gz` 时等于第一个校验值，是 `macsetup.tar` 时等于第二个。不一样就停下，删掉它重新发，
  什么都不要运行。贴回：输出。
- 账户 `macadmin`，解开（`<版本>` 换成运维告诉你的版本名，例如 `v4`），然后演练，代替第 8 步：
  `rm -rf ~/macsetup && mkdir ~/macsetup && tar -xf /Users/Shared/macsetup.tar* -C ~/macsetup --strip-components 1 && echo '<版本>' > ~/macsetup/.macsetup-commit`
  `MACSETUP_DRY_RUN=1 ~/macsetup/bootstrap.sh --user macuser`
  应当看到：和第 8 步一样，只是没有"下载部署包"那一行。之后从第 9 步接着做。
- 用户部分，在 `macuser` 的「终端」里，代替入口命令 2（同一个文件，`macuser` 也能读）：
  `rm -rf ~/macsetup && mkdir ~/macsetup && tar -xf /Users/Shared/macsetup.tar* -C ~/macsetup --strip-components 1 && echo '<版本>' > ~/macsetup/.macsetup-commit && ~/macsetup/user-setup.sh`
  应当看到：和入口命令 2 一样。
- 一条命令做完系统部分（代替上面的解开、演练，和第 9、39 到 43 步）：运维在自己的电脑上为这台 Mac 生成的交付卡
  上有一整行，它先找到 `/Users/Shared` 里唯一的 `macsetup.tar.gz` 或 `macsetup.tar`，核对上面两个校验值，一致才解开到
  一个临时文件夹，运行里面的 `deliver.sh`。`deliver.sh` 先显示这是哪台 Mac、哪个账户，要输入卡片上的机器昵称确认，
  然后：把部署包放进 `~/macsetup`；部署（带运维公钥和机器编号）；问一次运维网络的名字（只在提示里输入）；接入运维网络；
  在 `macuser` 的 `~/macsetup` 里放好同一个部署包（它第一次登录之后运行 `~/macsetup/user-setup.sh`）；最后列出还要由人
  来做的步骤。中途停下时，改好之后重新粘贴同一行，做完的部分会跳过。
  接入运维网络有两种做法。默认：命令打印一行登录链接，运维在自己的电脑上打开并批准。另一种：运维事先在运维网络管理页面
  「Settings > Keys」里生成一把一次性认证密钥（「Reusable」和「Ephemeral」不勾，「Tags」打开并选交付标签，
  有效期 1 天，每台 Mac 一把；用它接入的机器自带这个标签，命令里不用再写），存成文件
  `macsetup-ts-auth.key` 和部署包一起传过去，放进 `/Users/Shared`（`chmod 600`）；命令用它接入，不需要批准，用完
  （或者没用上）都从共享文件夹删掉，从不显示它的内容。没用上的密钥在管理页面撤销。
- 只看一部分检查：`~/macsetup/verify.sh --section tailscale,ssh,screen-sharing,uu`（各部分的名字见 `verify.sh` 开头）。
- 收尾（交付前）：删掉传过去的部署包。在当初收到文件的那个账户里（共享文件夹里的文件只有它的属主能删）：
  `rm -f /Users/Shared/macsetup.tar*; ls ~/Downloads/macsetup.tar* /Users/Shared/macsetup.tar*`
  （或者在 `macadmin` 里 `sudo rm -f /Users/Shared/macsetup.tar* /Users/Shared/ops-keys.pub`：`sudo` 能删别的账户放进去的文件。）
  再在 `macadmin` 和 `macuser` 里各运行一次（中途另外拷过一份时，也删掉）：
  `rm -f ~/Downloads/macsetup.tar*; ls ~/Downloads/macsetup.tar*`
  应当看到：每次 `ls` 都报 `No such file or directory`（zsh 报 `no matches found` 也一样）。`~/macsetup` 留着，
  以后维护要用。贴回：输出。

## 出了问题怎么撤回（在 `macadmin` 里）

- 自动登录：`~/macsetup/auto-login.sh disable`
- 7×24 设置、远程登录和屏幕共享：`~/macsetup/rollback.sh --settings`（远程登录和屏幕共享恢复为部署前的状态）
- Tailscale 和 SSH：`~/macsetup/rollback.sh` 回到不含它们的配置时，先退出 Tailscale 登录，再卸下 Tailscale、
  删除它在本机的记录，并把远程登录恢复为部署前的状态
- 屏幕共享：`~/macsetup/rollback.sh` 回到不含它的配置时，屏幕共享、它的「仅这些用户」、VNC 密码的开关和
  `macadmin` 里 UU远程 的自动启动都恢复为部署前的状态
- 系统配置：`~/macsetup/rollback.sh`（首次部署没有可回退的配置时会说明）
- Homebrew 的属主不会自动改回。
- 彻底移除 Nix：`sudo /nix/nix-installer uninstall`

## 还没有验证的（全部都是）

上面每一步都没有在真机上完整做过。特别是：空白机上一条命令装好全部；Homebrew 交给 `macuser`
之后两个账户各自的 `brew`；普通账户下的 npm、uv、Claude Code 升级、Claude 桌面版自己更新、Docker；运维远程输入密码完成
两项授权；重启和停电后自动恢复；Tailscale 登录运维网络、只用密钥的 SSH、共享给使用者和换使用者时撤回共享
（第十部分）。屏幕共享这一部分还特别没有验证：
- 部署用命令打开屏幕共享之后，在 macOS 27 上能不能完全控制桌面，「系统设置」里是否显示为打开；
- 关闭「VNC 显示程序可以使用密码控制屏幕」用的设置项，和判断「远程管理」是否打开的方法；
- 「所有用户」改回「仅这些用户」的做法；
- UU远程 自己的「开机自动启动」和后台代理的设置在 UU远程 或 macOS 更新之后是否保留（两项在 2026-12-10 的测试机
  上的结果见 docs/ONBOARDING.md F-19）；
- 访问规则里，共享给使用者的账号连 5900（屏幕共享）是否真的被拒绝；
- 带交付标签的 Mac 在运维网络里：上面的规则是否让运维连得上 22 和 5900，在管理页面用「Edit ACL tags」给已经
  接入的机器加标签是否顺利、加完之后密钥是否仍然不过期；
- 运维网络没有打开 MagicDNS 时，`./verify.sh` 能否认出运维网络。

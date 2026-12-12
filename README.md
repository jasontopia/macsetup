# macsetup

在一台 Apple Silicon Mac mini 上部署一套固定的开发环境：运维管理员账户 `macadmin` 负责安装和
维护，没有管理员权限的普通账户 `macuser` 日常使用。脚本安装 Xcode Command Line Tools、Nix 和
nix-darwin 系统配置、Homebrew（交给 `macuser`，`brew install` 不需要密码）、Claude Code、Claude 桌面版（用 Anthropic 的
官方安装包装在 `/Applications`，`macuser` 能让它自己更新，不登录任何账户），以及一个只记录机器运行状况的监测程序。

逐步操作见 [docs/hand-steps.md](docs/hand-steps.md)。里面的入口命令是固定的：下载这个版本的
部署包，校验通过之后才运行。

## 部署包和它的校验值

版本 `v4` 的部署包只含脚本和系统配置（不含本说明和 `docs/`）：

```sh
curl -fsSLO https://github.com/jasontopia/macsetup/releases/download/v4/macsetup.tar.gz
shasum -a 256 macsetup.tar.gz
```

输出的第一列应当是：

```
1aefea95fb774d0082aeaef5086f121f13e266ba731ce8fd46ec9b64a4526d76
```

入口命令在运行任何内容之前做同样的校验，不一致就停下，什么都不运行。部署包里的文件和本仓库
`v4` 标签下的同名文件相同，可以这样对比：

```sh
mkdir bundle && tar -xzf macsetup.tar.gz -C bundle --strip-components 1
git clone -q --branch v4 https://github.com/jasontopia/macsetup.git repo
diff -r -x .git -x docs -x README.md -x .gitignore repo bundle && echo 相同
```

## 说明

- 所有步骤都还没有在真机上完整验证过；docs/hand-steps.md 是实测清单。
- 脚本的一些提示提到运维手册和测试计划，它们由运维保管，不在本仓库里。
- 本仓库的每个版本是一个提交和同名标签；部署包挂在同名的 Release 上。

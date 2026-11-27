# TitanLinkServer 的 MySQL 空库

TT 12.00.01 将账号、角色、战盟、排名和活动数据放在同一个 MySQL 数据库中。这里的初始数据来自 TT 的建库脚本和职业模板。新库包含七类初始职业、物品序号和活动计数器，玩家账号由管理员另行创建。

## 初始化

在工作区根目录打开 PowerShell。以下命令连接本项目的隔离实例 `127.0.0.1:33307`，使用数据库 `tt_s6`。MySQL 安装工具需要在 PATH 内，也可以传 `-MySql 'C:\Program Files\MySQL\MySQL Server 5.7\bin\mysql.exe'`。第一次设置凭据时，`mysql_config_editor` 会提示输入该实例的数据库密码。

```powershell
mysql_config_editor set --login-path=tt-install --host=127.0.0.1 --port=33307 --user=root --password
.\TitanLinkServer\mysql\Initialize-GameDatabase.ps1 -Database tt_s6 -Port 33307 -LoginPath tt-install -CreateDatabase
```

安装器依次运行 `schema.sql`、`routines.sql`、`castle.sql` 和 `services.sql`。在已有的 TT MySQL 库重复执行时，玩家记录、职业模板和序号会保留，存储过程和视图会重新创建。在线升级请先停止 TitanLinkServer，以免连接在存储过程切换期间发起请求。安装器会将所选库的默认排序规则设为 `utf8mb4_general_ci`，使过程参数和名字字段的比较一致。请为 TT 指定专用库。

安装账号需要在目标库建表、改索引和排序规则，创建或替换视图、创建或删除过程、执行初始化过程和写种子。可授予该专用库级别的 `ALL PRIVILEGES`。运行 TitanLinkServer 的账号只需要该库的 `SELECT, INSERT, UPDATE, DELETE, EXECUTE, CREATE TEMPORARY TABLES` 权限。将库名和连接参数写入 Link 的 `[MySQL]` 配置，运行密码通过 `TT_MYSQL_PASSWORD` 传给服务端进程。本机专用实例的启动脚本使用独立的数据库服务账号。

新版 GameServer 会区分新角色的职业出生点和已保存角色的位置。`Character.HasSavedPosition` 初始为 0，成功保存角色的事务将其设为 1。升级已有的 TT MySQL 库时，新增字段默认 0。旧版同时填写了创建时间与登录时间，两者都不足以证明角色保存过位置。若在升级之前已有玩家，可根据明确的成功存档记录逐角色核实并回填。请配套部署使用该字段的 GameServer 和 TitanLinkServer。

## 创建游戏账号

在 PowerShell 7.2 或以上执行下列命令。示例账号名为 `muplayer`，脚本会分别提示输入游戏密码和七位角色删除码。

```powershell
.\TitanLinkServer\mysql\New-GameAccount.ps1 -Database tt_s6 -Port 33307 -LoginPath tt-install -Account muplayer
```

账号名可用 1 至 10 个英文字母、数字或下划线。密码支持 1 至 10 个 ASCII 可见字符（不含空格），数据库保存随机盐和 PBKDF2-HMAC-SHA256 派生值，每个新账号使用 600000 轮。若通过脚本调用，可将 `SecureString` 分别传给 `-Password` 和 `-DeletionPin`。自动注册若仅提供密码，将使用随机删除码，管理员可在账号的 `sno__numb` 字段查看原版普通服使用的前七位。相同账号再次注册会报错，现有密码保留。

## 数据库验证范围

本机实测 Oracle MySQL 5.7.44，空库安装后共 76 张基础表、1 个角色预览视图和 61 个存储过程。在独立验证库中创建账号和角色，写入地图坐标、Zen、3776 字节背包、180 字节技能列表和 50 字节任务记录，断开连接、重新执行初始化，再以新连接读回比较，数值和二进制内容均一致。六个并发建角请求占用五个不同的角色栏位，第六个收到已满结果，30 次并发物品取号各不相同。

## 1.04D 普通服联机验收

2026-11-27 实测备份客户端 1.04D，经 TitanCS 连接 TT 12.00.01 普通服，在账号 `ttproof` 的第一个栏位建立剑士 `ReadbackTT`。普通服于 13:45:21 UTC 记录第一次选角进图，13:46:09 保存并退出。MySQL 记录地图 0、坐标 (113, 133)。13:46:32 同账号重新登录，13:46:36 同一角色再次进入地图 0，读档前后的 3776 字节背包校验值一致。

首次联调发现，旧普通服会在读入下线坐标后重新分配低于 6 级角色的出生点。这个 1 级剑士因此出现在 (132, 134)。修复后，Link 在角色存档事务成功时设置 `Character.HasSavedPosition`，并把该标记随内部读档回包传给普通服。首次建角仍按职业和等级出生；已有存档的低等级角色在普通地图使用上次保存的位置，活动地图仍执行各自的回城规则。新普通服也接受旧版 Link 的原长度回包，此时沿用旧出生规则。MAIN 的通信格式沿用原版。

完整工作区内，`TTBuild/logs/1.04D-character-session.log` 保存首次联调的只读采样，`TTBuild/logs/1.04D-position-retest.log` 记录修复后的坐标复测，`TTBuild/runtime/server/GameServer/LOG/20261127_Main.log` 记录各次登录、选角与写档。`TTBuild/Get-LocalCharacterState.ps1` 可以查看测试账号当前的登录、栏位、坐标和背包校验值。

修复后使用同一位 1 级剑士复测。13:57:20 UTC 普通服记录玩家在地图 0 的 (99, 129) 返回选线，13:57:26 退出存档。13:57:44 账号重新登录，原 MAIN 的日志记录再次选中 `ReadbackTT` 并完成 3D 主场景初始化。13:58:03 再次退出后，MySQL 中的坐标仍为 (99, 129)，背包长度及 SHA-256 与本轮第一次退出时一致。

# Coldcard 发生了什么

Oath Research · September 3, 2026

https://oathwallet.org/zh-Hans/articles/coldcard-weak-seed-crisis-complexity-verifiable-wallet-security

Coinkite：Coldcard 安全公告——受影响版本、熵的范围、修复版本与迁移指引。

据 Coinkite 的[官方安全公告](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/)所述，受影响固件采用了一条有缺陷的种子生成路径。在 Mk2 或 Mk3 的 4.0.1 至 4.1.9 固件上创建的钱包种子存在风险，除非用户加入了足够的私密、独立骰子熵，或用一个强且唯一的 BIP39 密码短语形成了额外屏障。该公告还涵盖 Mk4、Mk5 和 Q 设备在各自修复后的 Standard 或 Edge 版本发布前生成的种子。对于这些较新的设备，Coinkite 报告称熵约为 72 位，而非预期的 128 位。

故障起源于 2021 年 3 月发布的固件，并潜伏多年。硬件保护机制确实在保护交给它的秘密；问题在于，秘密生成流程没有提供预期的不确定性。一旦攻击者能以可行成本穷举可能的种子，公开区块链便提供了完美的集合成员检验：派生地址、查看其中是否有资金，再用任何恢复出的密钥签名。整个过程无需钓鱼提示、USB 会话、被盗包裹或物理接触。

钱包种子的安全，并不取决于它在人看来是否随机；而在于任何对手都无法切实辨别或枚举其底层可能性。每增加 1 位熵，搜索空间就扩大一倍。从 128 位降至 72 位，绝非让种子“稍微弱一点”，而是少了 56 次工作量翻倍。若有效搜索空间更小，原本在天文尺度上不可能完成的搜索，就会变成一项工程任务。

恢复词在语法上仍然有效。地址看起来一切正常。硬件照常签名。备份也能正确恢复。这是一种静默失效：所有看得见的操作仪式都可能顺利完成，但安全前提早已崩塌。正因如此，随机数生成既需要围绕连接逻辑开展确定性测试，也需要围绕熵源进行真机仪器化检测，还需要能把已审查源代码与实际出货固件关联起来的发布证据。

## 更新固件无法修复旧种子

修复后的固件只会纠正今后的种子生成，无法追溯性地为已存在的种子增加熵。将该种子恢复到新硬件上，钱包仍受同一个脆弱秘密控制。更换金属外壳、安装移动应用，或把这些恢复词转移到另一个品牌，都不会改变密钥。必须把资金转移至由全新生成且受到独立保护的种子所派生的地址。

截至 2026 年 9 月 3 日核验时，Coldcard 状态页面将 Mk4/Mk5 Standard 5.6.1 与 Q Standard 1.5.1Q 列为建议采用的 Standard 版本。最低修复版本分别为：Mk2/Mk3 4.2.0 或更高版本；Mk4/Mk5 Standard 5.6.0 或更高版本；Q Standard 1.5.0Q 或更高版本；Mk4/Mk5 Edge 6.6.0X 或更高版本；以及 Q Edge 6.6.0QX 或更高版本。发布轨道至关重要：数字更大的 Edge 版本，并不自动等同于已修复的 Standard 版本。

### 如果你可能受到影响

- 

确认设备型号、发布轨道、生成种子时所用的固件，以及官方规定的独立骰子例外是否明确适用。若不能确定，就按种子已受影响处理。

- 

只遵循官方指引。直接打开 Coldcard 的安全公告与安全状态页面，核验已签名固件和公布的哈希值，并拒绝未经请求的“迁移协助”。任何正当协助者都不需要你的恢复短语。

- 

在已修复的环境中创建一个全新种子。不要编辑、打乱或向旧短语追加词语。新钱包需要新的熵。若余额重大，应考虑采用独立实现或设计得当的多重签名策略，避免某一家厂商的种子生成路径成为唯一的信任根。

- 

转入资金前先验证恢复流程。私下记录备份，在受控流程中执行恢复，并确认预期的公开指纹或收款地址。从未经过测试的备份只是一项假设。

- 

先小额测试，再转移余款。转移全部余额前，先核验目标地址与确认结果。不要仓促行事，但也不要把从容有序的流程误解为可以拖延处理暴露种子的许可。

- 

停用旧种子。固件更新和事后添加的强密码短语都无法修复它。保留税务或法律所需的记录，但不要留存不必要的秘密副本。

Coinkite 表示，在受影响的 Add Dice Rolls 工作流中，至少 50 次公平、独立且私密的掷骰，单靠骰子就提供了至少 128 位熵；99 次或更多则提供约 256 位。具体条件至关重要。若序列被记录、被他人观察、存在偏差、不独立，或其状况不确定，就不能仅凭次数臆断它是安全的。一个预先存在的强 BIP39 密码短语或许能增设一道屏障，但 Coinkite 仍建议迁移，也没有把密码短语描述成对种子的修复。

## Oath 如何保护你的密钥

Oath 采用不同的资产保管架构：它是一款源代码公开的 iPhone 与 iPad 应用，而不是专用硬件签名器。其[公开代码库](https://github.com/OathWallet/oath-wallet)依据 MIT 许可证公开移动客户端与构建说明。其[已发布的安全模型](https://oathwallet.org/data/security-model.json)说明，钱包秘密通过应用作用域内的 iOS Keychain 存储，并采用仅限本机的保护方式；本地数据库保存的是不透明引用，而非恢复短语或私钥。交易在设备上构建并签名，随后才把已签名数据发送给网络基础设施。

Apple 的[平台安全文档](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web)介绍了强制代码签名、开发者身份识别、自动与人工 App Store 审查、沙盒机制及运行时签名强制执行。其[Keychain 文档](https://support.apple.com/guide/security/secb0694df1a/1/web/1)介绍了逐项保护，以及 Secure Enclave 对 Keychain 密钥处理的参与。这些都是真实的平台控制措施；但它们并不意味着 Oath 的区块链私钥本身就是 Secure Enclave 密钥，Oath 也从未作出这项声明。

### 发布记录

Oath 的[安全页面](https://oathwallet.org/security)介绍密钥的存储方式，并提供发布记录的链接。

每份审查报告都列明源代码版本、检查项目和结果。

请将你使用的版本与报告中的版本进行比较。

使用 Oath 时，你可以在自己的设备上核对交易并签名。

继续阅读 Oath 关于[Create your first wallet](https://help.oathwallet.org/articles/create-wallet)、[BIP39 密码短语](https://oathwallet.org/articles/add-bip39-passphrase-oath-wallet)、[自主保管安全模型](https://oathwallet.org/articles/what-never-leaves-iphone-oath-self-custody-security-model)以及[应用密码与隐私控制](https://oathwallet.org/articles/lock-oath-down-passcode-face-id-auto-lock-app-switcher-privacy)的指南。

## 主要与技术资料来源

- 

[Coinkite：Coldcard 安全公告](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/)——受影响版本、熵的范围、修复版本与迁移指引。

- 

[Coldcard：当前安全状态](https://coldcard.com/security/status)——当前版本、独立验证的范围与局限，以及事后分析状态。

- 

[Apple 平台安全：应用安全与代码签名](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web)——iOS 分发、沙盒与运行时完整性控制。

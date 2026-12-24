# AGENTS.md

## 出包与 out/ 目录(用户裁定 2026-12-24)

- `out/` 只放 hap 本体,**不输出 `SHA256SUMS-*.txt` 台账**(历史件已于 2026-12-24 按用户裁定全部删除)。需要校验和时现场计算 sha256 报给用户,不落盘。
- hap 命名沿用 `Breeze-<versionName>-s<序号>-<短描述>-release-unsigned.hap`(序号 = out/ 现存最大序号 + 1,与 `SELF_TAG` 无关)。
- `docs/BUILD_ENV.md` 的产物表/枚数台账**不主动补登**,仅用户明确要求时才登记。
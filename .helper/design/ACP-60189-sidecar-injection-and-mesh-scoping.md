# ACP-60189 · Sidecar 注入与网格范围文档自动化测试设计

[ACP-60189](https://jira.alauda.cn/browse/ACP-60189) · 实施版 · 2026-12-23

基线为 `servicemesh2-docs/master@ee9a041` 和 `docs-runme-tests/main@71d96cb`。

## 1. 目标与范围

新增 **2 个可独立运行的 Case、6 个按文档报告的 DocTest**。注入测试验证新建 Pod 获得了哪一个代理，范围测试验证指定代理收到哪些服务配置。两组各自安装和回收测试网格，避免默认标签和全局发现配置影响现有 Case 3 的网关、mTLS 和调用链测试。

两组文档位于 `docs/en/installing/` 下的 `sidecar-injection/` 和 `installing-service-mesh/scoping-the-service-mesh/`。两个 `index.mdx` 都没有代码块，其说明由下列场景覆盖。6 篇正文共 40 块，原先均未命名、无同名脚本。补充 19 块后共 59 块。

| 文档 ID | 文档名，省略 .mdx | 原有块数 | 验收重点 |
| --- | --- | ---: | --- |
| ASM-DOC-037 | `identifying-the-revision-name` | 2 | InPlace 和 RevisionBased 的活动修订名 |
| ASM-DOC-038 | `sidecar-injection-with-labels` | 21 | 整个命名空间注入、排除单个工作负载、单独选择 Pod |
| ASM-DOC-039 | `sidecar-injection-with-istiorevisiontag` | 13 | 默认别名指向非默认修订并实际注入 |
| ASM-DOC-040 | `using-sidecar-import` | 1 | 消费方按命名空间和主机导入 |
| ASM-DOC-041 | `using-export-to` | 1 | 服务仅对自身和指定命名空间可见 |
| ASM-DOC-042 | `using-discovery-selectors` | 2 | 控制面过滤未选中命名空间，再动态纳入 |

文档与脚本统一使用 `labels`，旧页面通过静态跳转保留入口。覆盖文中实际示例，暂不扩展到升级、Ambient、多集群、网关、全部选择器组合或访问控制测试。

## 2. Case 14 · Sidecar 注入

现有 `deploying-the-bookinfo-application` 测试先标记命名空间再部署，无法给出未注入基线。复用 `bookinfo:create-namespace` 和 `bookinfo:deploy-application` 两块，保留 Restricted PSA，跳过预先启用注入和创建网关。每个场景使用新建的 `bookinfo`，先等 6 个 Deployment 就绪。

| 顺序 | 控制面与文档 | 操作和必须看到的结果 |
| --- | --- | --- |
| 1 | InPlace · 037 | 复用 `install-mesh`。`Istio/default` 和 CNI 就绪，活动修订为 `default`。按名称定位 `kubectl get istiorevisions` 的对应行，校验命名空间、Ready、Healthy 和版本。 |
| 2 | InPlace · 038，namespace | 全部 `1/1` → 给命名空间加 `istio-injection=enabled` → 原 Pod UID 和容器保持不变 → 执行文档重启命令 → 全部换成新 Pod 且 `2/2`。再给 `ratings-v1` 的 Pod 模板设置 `sidecar.istio.io/inject: "false"`，仅它回到 `1/1`，其余五个保持 `2/2`。 |
| 3 | RevisionBased · 037 | 回收 Bookinfo、删除本轮的 `Istio/default`，等旧修订、注入 Webhook 和 istiod 退出，保留 CNI。取 `install-mesh:create-istio` 中的当前清单，仅增加 `spec.updateStrategy.type=RevisionBased` 后重建，保留版本和 seccompProfile。活动修订应为 `default-v1-31-6`（按实际版本推导），且不存在默认修订或默认 Tag。 |
| 4 | RevisionBased · 038，pod | 新建无注入标签的 Bookinfo，全部 `1/1`。把实际修订写入 `ratings-v1` 的 `spec.template.metadata.labels["istio.io/rev"]`，仅它变为 `2/2`，其余五个仍为 `1/1`。完成后回收 Bookinfo。 |
| 5 | RevisionBased · 039 | 新建未注入的 Bookinfo。执行文档查询、写文件和 apply，等待 `IstioRevisionTag/default` 的 `Reconciled=True` 和 `NotReferencedByAnything`，`spec.targetRef` 为 `Istio/default`，`status.istioRevision` 等于当前活动修订。检查全部 `1/1`，打默认注入标签并重启。全部变为 `2/2`，确认这些代理连接到目标修订，再检查 Tag 的 `Healthy` 和 `InUse=True`。 |

**判定细节**

- 从 `Istio/default` 的 `.status.activeRevisionName` 取实际值，与策略推导值和 `IstioRevision` 交叉核对。038 的 `my-mesh` 是示例，将文中可替换值标为 `<revision-name>`，保留示例并解释替换方式。039 创建 Tag 时尚无使用者，示例中的 `IN USE=True` 应放在工作负载接入后验证。
- 按 `details-v1`、`productpage-v1`、`ratings-v1`、`reviews-v1`、`reviews-v2`、`reviews-v3` 分组，逐个等待 rollout 完成、旧 Pod 退出。校验所有预期工作负载均有 Ready Pod，按行比对示例中的 READY 和 Running。忽略随机后缀、AGE、重启次数和行序。结合实际 Pod 的 `istio-proxy` 验证注入，兼顾普通容器和 `restartPolicy: Always` 的原生 Sidecar。用 `istioctl proxy-status --revision <revision-name>` 精确匹配新 Pod 和命名空间，避免其他代理造成误判。
- 标签页两处 `kubectl edit` 需要交互，后面的 Deployment 片段还把 `name`、`namespace` 和 `labels` 放到了 `metadata` 外。改成 `kubectl -n bookinfo patch deployment ratings-v1 --type=merge --patch-file <文件>`，紧邻的 YAML 精简为 `spec.template.metadata.labels` 补丁，写明保存文件名。读者和测试使用同一份补丁，避免修改顶层标签或替换整个 Deployment。
- 037 和 038 各执行两次。038 用单次命令环境变量 `INJECTION_SCENARIO=namespace` 或 `pod` 明确选择章节，日志打印场景与活动修订。缺少参数或修订类型不匹配时报错。完整 Case 必须覆盖两个场景，Allure 沿用现有重复执行序号。

## 3. Case 15 · 网格范围

在独立的 InPlace 网格中复用 Bookinfo 创建和部署块，部署前调用 `bookinfo:enable-sidecar-injection-inplace`，在 `client` 和 `scope-other` 分别部署带代理的 curl。`external-services` 放两个独立的 ServiceEntry，主机为 `example.com` 和 `other.test`，端口均为 80，使用 STATIC 和测试地址，无需公网请求。先确认没有其他 Sidecar、导出限制或发现过滤影响这些对象。

三篇文档各补一小段前提、验证命令、预期可见性和撤销步骤。用 `istioctl proxy-config clusters deployment/<workload> -n <namespace> --direction outbound -o json` 读取实际配置。按 `outbound|端口||完整主机名` 精确匹配数组中的 `name`，Bookinfo 使用 9080，curl 和两个外部主机使用 80。服务域名按测试集群解析。超出范围的请求可能走透传路径，HTTP 成败不能证明配置是否下发。

| 顺序 | 文档及变更 | 必须可见 | 必须不可见 | 撤销与复验 |
| --- | --- | --- | --- | --- |
| 1 | 040 在 `client` 应用文中的 `Sidecar/default` | 从 client 看，本地 `curl`、bookinfo 的 `details` 和 `ratings`、`example.com` | 同一代理看不到 `scope-other` 的 curl 和 `other.test` | 同期 bookinfo 代理仍能看到两个被排除项。删除 Sidecar，client 重新看到两项 |
| 2 | 041 给 `bookinfo/details` Service 加 `networking.istio.io/exportTo: ".,client"` | bookinfo 的 productpage 和 client 的 curl 都能看到 details，scope-other 的 curl 仍能看到 ratings | scope-other 的 curl 看不到 details | 删除该注解，三个观察者重新看到 details。Service 的 selector 和端口保持不变 |
| 3 | 042 先标记 `istio-system`、`client`、`bookinfo`，再给 `Istio/default` 设置文中选择器。`scope-other` 只保留注入标签 | client 的 curl 仍看到本地服务和 bookinfo 的 details | client 看不到 `curl.scope-other.svc.<域名>`，该 Service 在 Kubernetes 中仍存在 | 给 scope-other 补 `istio-discovery=enabled` 后重新可见。再去掉该标签，确认消失。撤销选择器后应再次可见，最后恢复标签 |

**避免假通过**

1. 每次变更前证明所有待排除项确实可见。040、041 的撤销复验通过后才进入下一项，影响整个控制面的 042 最后执行。
2. 每次读取必须成功，JSON 必须有效且包含固定正例。对同一观察者在同一份快照中判断正反例。每 3 秒轮询，最多 120 秒，连续两次满足才通过。命令失败、空数组、缺少观察者、超时均不得判为“不可见”。超时打印观察者、预期和实际差异以及相关资源状态。
3. 041 原例的 `spec: ...` 不能直接应用，改为针对已有 Service 的 metadata 合并补丁。042 原例缺少资源名，作为 `spec.values.meshConfig.discoverySelectors` 的局部补丁使用。仅修改目标字段，保留控制面其余配置。限制发现范围后不依赖被排除命名空间的代理作观察者。

## 4. MDX 代码块和脚本映射

下表按基线行号列出原有 40 块。前缀与动作以 `:` 拼接，`*` 表示同时给紧随其后的示例加 `-output`，例如 `injection-rev:list-output`。输出统一为 `text`，只读不执行。模式 A 执行命令，B 校验固定输出，C 读取 YAML，D 镜像替换，H 替换占位符，I 校验动态输出。每个带星号的输出均由 `runme print` 读入并参与断言。

| 前缀 | 步骤与原始行号 → 动作 | 模式 |
| --- | --- | --- |
| `injection-rev` | 20/26 list* | I |
| `injection-label` | 24/32 get-default*，41/49 before-ns*，61/67 enable-ns*，73 restart，81/89 after-ns* | I、I、B、A、I |
| `injection-label` | 111 exclude，117 exclude-patch，143/151 after-exclude* | 先 C 写补丁，再 A、I |
| `injection-label` | 169/177 get-revision*，186/194 before-pod*，206 select，212 select-patch，238/246 after-pod* | I、I、C+H 写补丁、A、I |
| `injection-tag` | 24/30 get-istio*，41 tag-yaml，54 apply，60/66 get-tag* | I、C、A、I |
| `injection-tag` | 75/81 before*，93/99 enable-ns*，105 restart，113/119 after* | I、B、A、I |
| `scope-import` | 11 sidecar-yaml | C，明确应用到 client |
| `scope-export` | 13 service-patch | C，合并到 bookinfo/details |
| `scope-discovery` | 49 label-control-plane，55 istio-patch | A、C，合并到 Istio/default |

**补充的块**（同前缀下按执行顺序列出）

- `injection-label` 增加 `check-existing-pods`、`verify-default` 和 `verify-proxies`，分别用于在打标前后比对 UID 和在注入后核对代理归属。`injection-tag` 增加 `verify-proxies`、`cleanup`，注入后重用 `get-tag`。原命令 `kubectl apply -f istioRevisionTag.yaml` 在独立临时目录执行，避免覆盖仓库中的文件。
- `scope-import` 增加 `apply`、`clusters`、`cleanup`，`scope-export` 增加 `patch`、`clusters`、`cleanup`。`scope-discovery` 增加 `label-workloads`、`patch`、`clusters`、`include-other`、`exclude-other`、`cleanup`。查询块用 H 替换观察者并复用于变更前、变更后和恢复后，预期用正文表格表达。清理块仅撤回示例引入的配置。
- 新增 6 个同目录可执行 `runme-test_<文档名>.sh`，每篇一个 `test_*`。039–042 有明确撤销步骤，增加 `cleanup_*`，编排拆为 `--no-cleanup` 和 `--cleanup-only`，撤销复验包含在清理阶段。037 只读，038 的临时 Bookinfo 由场景统一回收。多行块先检查 `runme print` 返回值，再用 `bash -e -o pipefail -c` 执行。YAML 使用 C，避免 `runme run` 仅回显。

## 5. 双仓接入与隔离

| 位置 | 改动 |
| --- | --- |
| `servicemesh2-docs/master` | 修改上述 6 篇 MDX 和对应新脚本。文档专属断言、示例和预期留在文档仓库。 |
| `docs-runme-tests/main` 的 `projects/mesh/` | 增加两组用例共享的测试环境准备与回收函数，并提供两个独立 Case 入口脚本。入口分别创建自己的记录目录、加载 kubeconfig、安装网格并负责清理。复用 `project.sh`、`framework/common.sh`、`verify.sh`，不改变通用引擎。 |
| `run-mesh-all.sh` | 在 Case 2 后、Case 3 前串行调用两个独立入口，保留 Case 14/15 编号。两组不复用 Case 3 的网格，每组单独安装和清理，结束保留 Operator 和 CRD。 |
| `lynx/case-ids.tsv`、`docs/test-catalog.md`、`docs/dailybuild.md` | 登记 6 个文档 ID、脚本路径与命令，列出两个 Case 的标签和运行依赖。编号为 037–042。 |
| `lynx/assets-manifest.tsv`、`lynx/docs-refs.tsv` | Bookinfo、curl 的 istio-1.31 URL 均已登记。沿用 `kubectl_apply_with_mirror` 和 Mesh v2 Test Suite 镜像映射。为固定 client 和 scope-other 命名空间补充各自的 curl 部署块，分别命名为 `scope-import:deploy-client`、`scope-import:deploy-other`，模式 D。联合构建时临时指定文档分支或 SHA。 |

**编排约束**

- 用例只在专用单集群运行。先核对上下文，检查固定名称的命名空间、控制面、CNI、默认 Tag 和注入 Webhook 等是否已占用。遇到非本轮对象即停止该场景并报告冲突。用 `RUNME_TEST_RUN_DIR` 记录本轮创建的资源、UID、原始字段和标签，跨进程清理时先核对归属。辅助函数使用 `_mesh_` 前缀，防止被 `run.sh` 当成测试或清理入口。
- 在已载入测试 kubeconfig 的环境中执行准备和回收。使用 `bookinfo:cleanup` 删除本轮 Bookinfo，等待命名空间彻底消失再重建。对 curl 复用同一已登记 URL，ServiceEntry 仅作为测试前提，随测试命名空间回收。共享环境在 040 前就绪，直到 042 撤销复验后释放。
- Case 14 和 Case 15 不是 Case 3 的前置步骤，也不共享 Case 3 的控制面。Case 3 会在自身流程中安装和清理网格，无法为这两组测试提供独立的资源归属和失败回收边界。两个入口脚本因此各自管理完整生命周期，`run-mesh-all.sh` 只保留选择和报告逻辑。
- 失败时停止后续依赖步骤，并始终执行逆序清理。先恢复选择器和标签、注解、Sidecar，再删除测试工作负载、Tag、测试网格与 CNI。正常卸载复用 `uninstalling-alauda-service-mesh --skip-operator-and-crds`，只在所有相关对象确认属于本轮时调用。安装中途失败按创建记录精确回收。已不存在视为已清理，权限、超时或 UID 变化须报告。
- 逐步检查返回码。`if ( ... )` 内不能只靠 `set -e`，显式保留测试与清理两份结果。普通失败记 `case_end 1`。若全局配置或默认注入规则残留会污染后续用例，记录残留并通过 `case_end_fatal 1` 中止。禁止把失败降为跳过。

## 6. 验证与交付

**设计阶段已核对**。在临时副本给原有 40 块添加拟定名称，`runme list` 和 `runme print` 全部可识别、可读取。基线的 case ID、资产、文档 ref、Shell 兼容性四项自检通过。用 `lynx/case-filter.sh` 验算了 4.6.0 的 `dailybuild_mircos_g1.yaml` 单集群表达式 `not elasticsearch and not upgrade and not multicluster`，两组均命中。`smoke` 和 `multicluster` 均不命中新组，建议保持当前 release-config。

**验收流程**

1. 对新增脚本执行 `bash -n`，检查可执行位、文档 lint、块名全仓唯一和脚本对所有命名块的覆盖。重跑 `lynx/check-{case-ids,manifest,docs-refs,shell-compat,runtime-shell}.sh` 各项及镜像内 `lynx/smoke-test.sh`。用固定输出样本验证缺少 ratings、额外代理、空 JSON 和读取失败均会报错。
2. 在已配置的 `docs-runme-tests` 环境分别执行下列命令。除恒选的初始化外，应各自仅选中目标 Case。用 `summary.json` 和 JUnit 核对文档名及结果，在 Allure 核对六个文档 ID，确认 037、038 各两次测试均可区分。

```bash
CASE_TYPE=injection ./run-mesh-all.sh
CASE_TYPE=scoping ./run-mesh-all.sh
```

3. 离线环境复跑，确认无公网下载。分别模拟 Tag 创建后失败和选择器生效后失败，检查测试仍记失败、资源恢复、再次运行通过。检查后续常规 Bookinfo 注入不受影响。
4. 两仓联调镜像先将 `MESH_DOCS_REF` 指向文档 PR 的 SHA，验证配套 MR。按仓库维护手册先合文档 PR，再恢复 `MESH_DOCS_REF=master` 并复验、合框架 MR。两次合入之间避免用旧 ID 清单构建新文档镜像。

**联调记录（2026-12-23）**

- 在 ACP 4.5 的 global 单集群上使用 Service Mesh v2 Operator v2.3.0-rc.5、Istio 1.31.6-asm-rc.1 和 Mesh v2 Test Suite，Bookinfo 与 curl 均读取预置清单。两组各 8 条 DocTest 记录（含安装、清理和卸载），首轮完整成功时分别耗时 371 秒和 373 秒，未计入环境初始化。
- 未引用的 Tag 实测为 `NotReferencedByAnything`，此时 `Reconciled=True`。接入后再校验 `Healthy` 和 `InUse=True`。
- 验证了 Tag 创建后失败、发现选择器生效后失败两条清理路径。文档仓库的 `bash .helper/tests/sidecar-assertions.sh` 和 `bash .helper/tests/sidecar-cleanup.sh` 分别验证断言和清理边界。框架仓库的 `bash framework/tests/mesh_sidecar_fixtures_test.sh` 离线验证 UID 归属、卸载条件和失败回收。

# APT · EE3070 智能盲杖

[English](README.md) | **简体中文**

CityU EE3070 课程项目（L01 · Group 7）。在一根普通折叠白手杖上装 Raspberry Pi 5、Raspberry Pi Pico H、测距传感器和一个摄像头，用语音和振动提醒前方障碍和路面危险。用户说一句话就能开始步行导航，也可以按键问"前面是什么"。

> **当前状态**：课程演示原型。所有自动测试都用模拟硬件。实机只做过台架和短时检查，没有做过现场出行验收，也没有让视障用户实际使用过。下面的数字都来自 `docs/` 里的测试记录，适用范围见各文档。

---

## 它能做什么

| 功能 | 怎么用 | 实现位置 |
|---|---|---|
| **语音唤醒** | 说"Hey APT"（嘿，阿帕次）唤醒，不用按键。识别整句转写后匹配唤醒词，没有用关键词模型 | `pi/cane/vision/wake_word.py`，[说明](docs/pi-voice-wake.md) |
| **说目的地导航** | "Hey APT, take me to the nearest MTR station"。按 iPhone 的位置搜附近地点，读出最近 3 个，选定后按 **K1** 出发。逐段播报转向，走错方向会提示并重新规划 | `pi/cane/vision/destination_dialogue.py`，`pi/cane/nav/` |
| **问前方（K4）** | 按 **K4** 或唤醒后提问，摄像头画面交给云端视觉模型回答 | `pi/cane/vision/wake_assistant.py`，[说明](docs/pi-k4-vision.md) |
| **测距优先** | 问"前面能走吗"时，只要测距传感器读到近处有东西，就直接在本地回答"前方约 N 厘米有障碍"，不等云端。云端只回答看到了什么，不会说"可以走" | `wake_assistant.py` 里的 `_walkable_answer` |
| **路面危险提醒** | 摄像头识别积水、坑洞或破损路面、楼梯，awareness 模式下还会提醒人群聚集 | `pi/cane/vision/`，[提醒规则](docs/v1-voice-alerts.md) |
| **过马路交接** | 路线遇到过街点时让用户停下，自己判断后按 K1 再继续。盲杖**不判断**能不能过 | `pi/cane/nav/navigator.py` |
| **唯一输出仲裁** | 所有语音和振动只走一个队列。安全提示可以打断导航句，朝向没确认时不发左右指令 | `pi/cane/arbiter.py` |
| **Pico 看门狗** | Pi 每 0.5 s 发心跳，Pico 3 s 收不到就自己响蜂鸣器、振动 | `pico/main.py` |

支持英语和普通话，导航转向提示目前有英语和普通话两套。

---

## 硬件

| 部件 | 说明 |
|---|---|
| Raspberry Pi 5 | 主机，跑视觉、语音、导航和输出仲裁 |
| Raspberry Pi Pico H（MicroPython） | 采集测距、读按键、驱动振动和蜂鸣器，与 Pi 经 USB 串口通信（JSON 行协议，约 20 帧/秒） |
| 北醒 TFmini-S 激光测距 | Pico UART1（GP8/GP9），斜向下看前方地面 |
| HC-SR04 超声波 × 2 | 装在盒子**左右两侧**，看左前方和右前方的障碍。见下方说明 |
| Logitech C270 USB 摄像头 × 1 | 640×480，15 fps |
| 按键 K1–K4 | Pico GP10–GP13 |
| 振动马达、有源蜂鸣器、COB 灯 | Pico GP14（PWM）、GP16、GP15（PWM） |
| 耳机 | AirPods（蓝牙）或 USB 耳机，经 PipeWire 输出，在预览页选择 |
| 麦克风 | 耳机麦克风或 USB 麦克风 |
| 定位 | 来自 iPhone Safari 页面（HTTPS），盲杖本身没有 GPS |

> **超声波命名与实物不一致**：两颗 HC-SR04 实际是左右安装，但代码沿用了早期"一颗朝前、一颗上仰看头部"的方案，名字还是 `front`/`up`（串口字段 `f`/`u`，Pi 侧 `front_m`/`up_m`）。`pi/cane/hazard.py` 里按"上仰"写的头部高度提醒（`obstacle_head`，1.2 m）与现在的装法不符，需要改成左右之前，不要把它当作头部高度检测。引脚：`front` 是 GP2/GP3，`up` 是 GP4/GP5（`pico/config.py`）。

### 按键

| 键 | 短按 | 长按 |
|---|---|---|
| K1（ok） | 确认：出发、已对正、已自行判断过街 | 求助提示音（只在本地响，不对外发送） |
| K2（dest） | 开始或结束说目的地 | 停止导航 |
| K3（repeat） | 重复当前导航提示 | 切换语言 |
| K4（mode） | 连上云端助手时问前方，否则开关 COB 灯 | 测试模式 |

---

## 系统结构

```
iPhone（开热点）── Safari 定位页（HTTPS 8443）──┐
                                               ▼
┌────────────────────── Raspberry Pi 5 ──────────────────────┐
│ python -m cane.vision.v2（集成服务，用户级 systemd）        │
│  ├ 摄像头 → 路面危险 / 人群识别（本地模型，约 1 次/秒）       │
│  ├ 唤醒 + 语音识别（SenseVoice）→ K2 目的地对话 / K4 问前方   │
│  │                     └→ 云端视觉/对话模型（Grok，经网关） │
│  ├ 导航（AMap / openrouteservice，可切换）+ 过街交接          │
│  ├ 唯一输出仲裁 → PipeWire → AirPods / USB 耳机              │
│  └ 预览与助手页 127.0.0.1:8000（/assistant/）               │
└───────────────┬────────────────────────────────────────────┘
                │ USB 串口（心跳、测距帧、按键、振动命令）
┌───────────────▼──────────── Pico H ─────────────────────────┐
│ TFmini-S · HC-SR04 ×2 · K1–K4 · 振动马达 · 蜂鸣器 · COB 灯 │
└─────────────────────────────────────────────────────────────┘
```

语音回答用 Piper 本地合成。危险提醒和转向提示都是预先生成的本地 WAV，运行时不走网络 TTS。

---

## 运行

### 1. 安装

```bash
python3 -m venv --system-site-packages .venv && . .venv/bin/activate
pip install -e '.[camera-v2,assistant,iphone,sensevoice]'
```

需要 Python ≥ 3.11。模型准备见 [地面模式安装](docs/pi-ground-local.md) 和 [K4 与 SenseVoice](docs/pi-k4-vision.md)。权重、WAV、视频和日志不入库。

### 2. 配置与密钥

- `config/config.toml`：导航和传感器配置，从 `config/config.example.toml` 复制后修改。
- `config/camera.unified.toml`：集成服务配置，从 `config/camera.v2.toml` 复制。要打开 `[navigation] enabled = true`，`[assistant]` 设为 `mode = "psyche_grok"`、`asr_backend = "sensevoice"`，`[distance] mode = "pico"`。
- 密钥只放环境文件 `~/.config/smart-cane/psyche.env`（权限 600，模板见 `.env.example`），**不写进 TOML，也不入库**：
  - `PSYCHE_API_KEY`、`PSYCHE_VISION_MODEL`、`PSYCHE_BASE_URL`：云端模型
  - `AMAP_KEY`（内地）或 `ORS_KEY`（香港，openrouteservice）：地图
- 地图服务在 `[nav] provider` 里选 `amap` 或 `ors`。高德 Key 查香港坐标会报错 10045，在香港要用 `ors`，见 [地图服务切换](docs/pi-map-provider.md)。

### 3. 启动

```bash
python -m cane.vision.v2 --config config/camera.unified.toml --mode awareness
```

部署时作为用户级服务 `smart-cane-camera.service` 运行，模板见 `deploy/camera-v2-user.service`。完整步骤见 [集成服务](docs/pi-unified.md)、[iPhone 配对](docs/pi5-iphone-navigation.md)、[云端网关部署](docs/pi-psyche-migration.md)、[耳机输出](docs/pi-audio-outputs.md)。

### 4. Pico 固件

```bash
pip install mpremote
mpremote cp pico/*.py :
```

拷到 Pico 根目录，重启后运行 `main.py`。引脚表在 `pico/config.py`。

### 5. 测试

```bash
pip install -e '.[web,pi,vision,camera-v2,asr,sensevoice,assistant,test]' ruff
python -m pytest -q
python -m ruff check --select E9,F63,F7,F82 pi pico tools tests
```

GitHub Actions 会在每个 PR 和 main 的推送上运行。CI 只用模拟硬件，测不到音量、识别率、算力和实物接线，见 [开发流程](docs/workflow.md)。

### 不连硬件的工具

| 工具 | 用途 |
|---|---|
| `tools/cane_route_check.py` | 在真实路线上按每秒一个定位点模拟实时步行，逐条检查转向提示，并注入走错、定位跳变和回头走 |
| `tools/cane_rehearsal.py` | 在电脑上走一遍 K1–K4 和唤醒流程 |
| `tools/cane_voice_samples.py` | 本地网页录唤醒词样本，看 SenseVoice 转写和是否唤醒 |
| `tools/cane_demo_location.py` | 演示用的模拟位置（**演示时要说明位置是模拟的**） |
| `distance_mac_viewer/` | macOS Chrome 测距与部件测试页：实时显示 TFmini-S 和两路超声波，测马达、蜂鸣器、灯和按键 |

### iPhone 配套 App（Walk Nav）

`navigation_24h/ios/` 是配套的 iPhone App（v1.5，显示名 "Walk Nav"，Bundle ID `hk.ee3070.NavigationCompanion`，iOS 17）。它可以不连盲杖、自己做语音步行导航：说 "Hey APT, take me to the nearest MTR station"，用 Apple 地图找地点和规划路线，逐段播报转向，走错方向会重新规划。界面和语音支持英语（默认）和普通话。转向规则（`Protocol/WalkGuide.swift`）和唤醒词匹配（`Protocol/VoiceCommands.swift`）分别移植自 `pi/cane/nav/navigator.py` 和 `pi/cane/vision/wake_word.py`，改动时两边要一起改。

```bash
swift test --package-path navigation_24h/ios --scratch-path /tmp/ios-build   # 纯逻辑测试（64 个）
xcodebuild -project navigation_24h/ios/NavigationCompanion.xcodeproj -scheme NavigationCompanion \
  -configuration Debug -destination 'generic/platform=iOS' DEVELOPMENT_TEAM=<你的 Team> build
```

云端目的地解析用的密钥从手机钥匙串读取，不在代码里。模拟器没有本机语音识别，麦克风路径只能在真机上测；演示盲杖时要关掉手机的监听，否则手机和盲杖会同时响应唤醒词。`navigation_24h/ios/README.md` 里蓝牙配对的部分对应另一个分支上的 ESP32 便携导航设备，main 上没有那部分代码。

---

## 测试记录里的数字

| 项目 | 结果 | 来源 |
|---|---|---|
| "Hey APT" 唤醒 | 一位组员录的 99 条唤醒样本里 90 条唤醒；3 条普通录音和 81 句日常句子里误唤醒 0 次 | [pi-voice-wake.md](docs/pi-voice-wake.md) |
| 模拟实时步行 | 每秒一个定位点在真实路线上走，发现 4 个问题并已修复：走错方向没提示、重新规划后长时间无声、首次定位打断语音、距离取整 | 提交 `e2ac572`，工具 `tools/cane_route_check.py` |
| Pi 实机预览 | 预览约 11.6 FPS，采集 14.9 FPS；路面各检测约 1 次/秒；59.3 °C，无降频 | [pi-deployment-20261103.md](docs/pi-deployment-20261103.md) |
| K4 云端问答 | 云端视觉单次 6.4–13.0 s，从按键到开始回答约 18 s（Pi 5 + AirPods Pro，2026-11-23） | [pi-k4-vision.md](docs/pi-k4-vision.md) |

---

## 已知限制

- **没有做过视障用户测试**，也没有现场出行验收。视觉部分已知有积水提醒偏晚、混合视频里的坑洞误报、楼梯重复提醒、俯拍人群漏检；楼梯验收未通过，见 [楼梯验收](docs/pi-stair-acceptance-results-20261030.md)。
- **盲杖没有 GPS**，位置来自手机，在小场地内转向提示不可靠。
- **盲杖不判断能不能过马路**，也不会说"可以走"。
- 唤醒率只用一位组员的声音测过，Pi 上常开监听的 CPU 占用没有测。麦克风会收进旁人的说话声。
- 云端问答要等 10 秒以上。AirPods 开机后不会自动重连，需要手动 `bluetoothctl connect`。
- openrouteservice 没有在 Pi 上配合真实手机在香港实测过。
- 超声波的代码命名与实物装法不一致，见上文硬件部分。

---

## 目录

```
pi/cane/            Pi 端 Python 包
  vision/           集成服务 v2、路面与人群识别、唤醒、云端助手、目的地对话、耳机输出
  nav/              地图服务（amap / ors / google）、导航器
  voice/            早期 python -m cane 用的录音、识别、预设目的地
  web/              诊断网页、iPhone 定位页与配对
  arbiter.py …      输出仲裁、危险评估、状态机、Pico 链路、提示句目录
pico/               Pico MicroPython 固件（引脚、超声波、TFmini、按键、输出、协议）
config/             配置示例（TOML）、场景与模型清单
deploy/             systemd 服务模板
tools/              提示音生成、手机配对、路线检查、演练、模型准备、回放验证
tests/              pytest
distance_mac_viewer/  macOS 测距与部件测试页
navigation_24h/ios/   iPhone 配套 App（Walk Nav，Swift）
docs/               设计、部署和验证记录
```

还有一条早期入口 `python -m cane`（`deploy/cane.service`），是 10 月方案里的独立导航和传感器控制器，代码里保留着双摄像头深度等部分，现在的集成服务没有用到这些。

## 文档

- 当前：[集成服务](docs/pi-unified.md) · [语音唤醒](docs/pi-voice-wake.md) · [K4 问前方](docs/pi-k4-vision.md)（其中"可以走/不可以走"一节已过时，以代码为准） · [K2 目的地对话](docs/pi-grok-destination.md) · [地图服务切换](docs/pi-map-provider.md) · [iPhone 配对](docs/pi5-iphone-navigation.md) · [云端网关部署](docs/pi-psyche-migration.md) · [耳机输出](docs/pi-audio-outputs.md) · [开发流程](docs/workflow.md)
- 视觉：[最新实机部署](docs/pi-deployment-20261103.md) · [提醒规则](docs/v1-voice-alerts.md) · [人群判定](docs/crowd-grouping-fix.md) · [四段视频综合测试](docs/comprehensive-video-round-20261103.md) · [地面模式](docs/pi-ground-local.md)
- 历史：[2026-10-08 原方案、预算与硬件清单](docs/plan-20261008.md)

## 许可

MIT，见 `LICENSE`。

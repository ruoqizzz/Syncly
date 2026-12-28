# SideView（并肩同看）

面向情侣、好友与家人的 **iPhone + iPad + Apple Vision Pro** 实时共享浏览器与网页视频同看 App（100% 苹果官方公开 API，面向 App Store 独立上架）。

## 核心特性

1. **双引擎实时同看（零注册账号）**
   - **Apple 原生 FaceTime SharePlay（`GroupActivities`）**：永久免费，Vision Pro 自动启用 `.sideBySide` 并排空间影院。
   - **6 位私密房间码（免 FaceTime）**：微信语音或电话连麦时也能 1 秒配对，通过极轻量 Cloudflare Workers Durable Objects WebSocket 全球边缘转发（零存盘、零日志）。
2. **共同浏览 + 自动视频对齐**
   - 逛网页时同步当前页面 URL、滚动进度与对方指尖光点；
   - 页面检测到 HTML5 `<video>` 时自动同步播放/暂停、延迟补偿时间戳与倍速（`0.75x ~ 2.0x`），带音画时钟重锁与防抖容差。
3. **StoreKit 2 买断制（支持家庭共享）**
   - `com.ruoqi.sideview.pro.lifetime`（Non-Consumable + Family Sharing），全动态 `product.displayPrice`。

## 快速开始

1. 用 Xcode 打开 `SideView.xcodeproj`：
   - Scheme **`SideView`**：iPhone / iPad（已关联 `Shared/Store/SideView.storekit` 本地测试配置）
   - Scheme **`SideViewVision`**：Apple Vision Pro
2. 部署 6 位私密房间码免费转发节点（可选）：
   ```bash
   cd Server && npm install && npx wrangler deploy
   ```
   将得到的 `wss://<your-worker>.workers.dev` 填入 App 内的「房间转发服务器设置」或 `RoomCodeTransport.defaultRelayURL`。

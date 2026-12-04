# OSS 中转：不用 Tailscale 也能连到 Hub

手机和另一台电脑平时直连口袋盘电脑上的 Hub（经 Tailscale 或同一局域网）。直连不上时，App 自动改走 **OSS 中转**：
请求先用 Hub 令牌加密，再放进你自己的阿里云 OSS 存储桶；Hub 每隔一两秒去取，处理完把加密的回复放回去。

- 不需要服务器、域名、公网 IP，也不占手机的 VPN 名额；国内外都能用。
- 阿里云只能看到密文（AES-256-GCM，密钥由 Hub 令牌派生）。
- 费用：每月约 1 元以内（主要是请求次数费）。
- 代价：经中转时每个请求要多等 1～4 秒；打开没缓存过的论文要等几秒。

## 1. 开通 OSS、建存储桶

1. 打开 <https://oss.console.aliyun.com/>，首次使用点“开通 OSS 服务”（按量付费，不用预付）。
2. **Bucket 列表 → 创建 Bucket**：
   - 名称：全网唯一，例如 `longjs-hydrospeak-7k3`；
   - 地域：离你近的，例如“华北2（北京）”；
   - 存储类型：标准存储；**读写权限：私有**；其它保持默认。
3. 在这个 Bucket 的 **概览 → 访问端口** 里，记下“外网访问”的 Endpoint，例如 `oss-cn-beijing.aliyuncs.com`。

## 2. 建一个只能访问这个存储桶的 AccessKey

不要用主账号的 AccessKey。

1. 打开 <https://ram.console.aliyun.com/> → **身份管理 → 用户 → 创建用户**：登录名称如 `hydrospeak`，访问方式勾选 **使用永久 AccessKey 访问**。
2. 创建后立即复制 **AccessKey ID** 和 **AccessKey Secret**（Secret 只显示这一次）。
3. **权限管理 → 权限策略 → 创建权限策略 → 脚本编辑**，粘贴下面的内容，把两处 `你的Bucket名` 换成第 1 步的名称，保存：

   ```json
   {
     "Version": "1",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": ["oss:PutObject", "oss:GetObject", "oss:DeleteObject", "oss:ListObjects"],
         "Resource": ["acs:oss:*:*:你的Bucket名", "acs:oss:*:*:你的Bucket名/*"]
       }
     ]
   }
   ```

4. 回到 **用户** 列表，给 `hydrospeak` 用户 **添加权限**，选刚才的自定义策略。

## 3. 在 Hub 上启用

1. 口袋盘电脑的 Hub 窗口 → “OSS 中转” 旁边的 **设置…**；
2. 填 Endpoint、Bucket、AccessKey ID、AccessKey Secret，点 **测试连接**，看到“OSS 连接正常”；
3. 勾选 **启用 OSS 中转**，保存。窗口上会显示“OSS 中转：运行中”。

## 4. 在手机和另一台电脑上

重新扫码（设置 › Hub › 扫码连接）或粘贴连接码，连接码里就带上了中转设置。
然后在 **设置 › OSS 中转** 点 **测试中转**，看到“Hub 在线”即可。

之后 App 会自动选线路：能直连就直连，连不上就走中转；设置页的 Hub 部分会显示当前线路。

## 常见问题

| 提示 | 处理 |
|---|---|
| 存储桶不存在 | Bucket 名称或 Endpoint（地域）填错了 |
| 没有权限 / 没有列举权限 | 检查第 2 步的权限策略，四个操作都要有，Resource 两行都要有 |
| AccessKey Secret 不正确 | 重新复制 Secret；没保存的话在 RAM 用户里新建一个 AccessKey |
| Hub 没有报到 | 口袋盘电脑关机、Hub 没运行，或 Hub 里没勾选“启用 OSS 中转” |
| 这台设备的时间不准 | App 会自动按 OSS 服务器时间校正；Hub 所在电脑请开启自动同步时间 |

连接码和二维码里含有令牌和 AccessKey，等同于密码，只发给自己的设备。

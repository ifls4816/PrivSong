# PrivSong 1.1 (22)

### 下载哪个文件

| 设备 | 文件 | 说明 |
|---|---|---|
| 安卓手机、平板 | `PrivSong-android-1.1-22.apk` | 调试签名。提示签名不一致时，需要先卸载旧版 |
| iPhone、iPad | `PrivSong-ios-1.1-22-unsigned.ipa` | 未签名，安装前需要自行签名 |
| Apple TV | `PrivSong-appletv-1.1-22-unsigned.ipa` | 未签名，安装前需要自行签名 |
| Windows（安装版） | `PrivSong-windows-1.1-22-setup.exe` | 未签名，首次运行可能有系统提示 |
| Windows（免安装） | `PrivSong-windows-1.1-22-portable.exe` | 单个文件，直接运行 |
| 网页端 | `PrivSong-web-1.1-22.tar.gz` | 解压后用 Node 22 运行 `npm start` |

### 新增

- 支持飞牛音乐服务器，登录时可以选择飞牛音乐或 Emby
- 新增 Apple TV 应用
- 新增网页端
- iPhone：在歌曲菜单和播放页里可以把单曲加入歌单
- 安卓手机：重做播放页和切换动画

### 改进

- 安卓：随机播放直接打乱队列，“下一首播放”会紧跟着播，关闭随机后恢复原来的顺序
- 安卓：登录失效时停在当前歌曲并提示重新登录，不再逐首跳过
- 安卓、网页端：码率没有超过所选音质的歌曲直接播放原文件，不再转码
- “上一首”总是切到上一首歌
- 文件已丢失的歌曲在歌单里标明“文件不可用”，不进播放队列

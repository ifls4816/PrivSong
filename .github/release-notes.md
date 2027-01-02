# PrivSong 1.1 (24)

### 下载哪个文件

| 设备 | 文件 | 说明 |
|---|---|---|
| 安卓手机、平板 | `PrivSong-android-1.1-24.apk` | 调试签名。提示签名不一致时，需要先卸载旧版 |
| iPhone、iPad | `PrivSong-ios-1.1-24-unsigned.ipa` | 未签名，安装前需要自行签名 |
| Apple TV | `PrivSong-appletv-1.1-24-unsigned.ipa` | 未签名，安装前需要自行签名 |
| Windows（安装版） | `PrivSong-windows-1.1-24-setup.exe` | 未签名，首次运行可能有系统提示 |
| Windows（免安装） | `PrivSong-windows-1.1-24-portable.exe` | 单个文件，直接运行 |
| 网页端 | `PrivSong-web-1.1-24.tar.gz` | 解压后用 Node 22 运行 `npm start` |

### 改进

- Apple TV：修复切换 app 时，播放页、发现页、专辑页等处的按钮显示成发亮的色块（首页的按钮在 1.1 (23) 已修复）
- Apple TV：修复歌曲列表和播放队列里，选中的那一行边缘被切掉一点

其他平台与 1.1 (23) 功能相同。

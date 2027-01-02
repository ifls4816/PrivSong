# PrivSong 1.1 (23)

### 下载哪个文件

| 设备 | 文件 | 说明 |
|---|---|---|
| 安卓手机、平板 | `PrivSong-android-1.1-23.apk` | 调试签名。提示签名不一致时，需要先卸载旧版 |
| iPhone、iPad | `PrivSong-ios-1.1-23-unsigned.ipa` | 未签名，安装前需要自行签名 |
| Apple TV | `PrivSong-appletv-1.1-23-unsigned.ipa` | 未签名，安装前需要自行签名 |
| Windows（安装版） | `PrivSong-windows-1.1-23-setup.exe` | 未签名，首次运行可能有系统提示 |
| Windows（免安装） | `PrivSong-windows-1.1-23-portable.exe` | 单个文件，直接运行 |
| 网页端 | `PrivSong-web-1.1-23.tar.gz` | 解压后用 Node 22 运行 `npm start` |

### 新增

- Apple TV：把私音放在主屏幕最上面一排，选中它时上方显示每日推荐的前 6 首，点封面直接播放。需要签名工具保留扩展和 App Group 权限，否则只显示静态图，设置页会说明原因

### 改进

- Apple TV：设置页改为左右两栏，左边是当前选中项的说明，右边只列能操作的项；修复音质选择页打开后没有选项
- Apple TV：播放页的歌词和播放队列，再按一次就关掉，回到打开它之前的内容
- Apple TV：修复光标进入歌词或播放队列后回不到控制按钮：在歌词里往下按几次，或在两者里往左、按返回键，都能回来
- Apple TV：修复切换 app 时，首页的搜索、歌曲、专辑等按钮显示成发亮的色块
- Apple TV：去掉睡眠定时和外网音质，始终按局域网音质播放，不再探测网络

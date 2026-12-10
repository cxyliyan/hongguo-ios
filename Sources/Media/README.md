# 渐进播放

`PlayerSession` 默认打开 `ProgressivePlayback`。`EpisodePreloadManager` 按剧集位置和所选清晰度管理本次播放，预加载复用相同的分块读取和校验流程。`MediaPreparer` 仍可读取旧版完整文件。

1. `MediaRangeHTTP` 只接受受信视频域的 HTTPS，发送有界 Range 请求，核对 HTTP 206、Content-Range、总长度和实际响应长度。拒绝忽略 Range 的整文件响应，不把上游地址、身份或密钥带入错误文案。
2. `ProgressiveSource` 跳过 mdat 读取顶层 box 与 moov 索引；moov 位于尾部时直接读取尾部范围。索引、文件、样本数量和大小均有上限。
3. `MP4Processor.streamPlan` 复用完整解密路径的验证器，保留全部文件偏移，将加密信令等长修复。读取某范围时补齐与之相交的完整加密样本，按该样本 IV 解密，再返回请求的切片；支持 8/16 字节 IV。
4. `ProgressivePlayback` 把虚拟明文 MP4 暴露给 AVPlayer，按请求的当前偏移逐块回复，直到该请求的实际范围满足后才 finish。拖动可直接补齐目标位置，无需补齐之前的媒体。
5. `ProgressiveCache` 保存已完成且带 SHA-256 的加密块。索引、文件长度、加密信息与首块共同参与缓存标识；损坏块重新获取。内存原始块约 4 MB，明文样本缓存通常不超过 8 MB（单个大样本除外），每个文件上限 512 MB。视频缓存默认 512 MB，可选 256 MB 或 1 GB。

## 连播与短时断网

- 当前集起播且缓冲稳定后优先解析下一集。自动连播只将紧接着的一集放入 `AVQueuePlayer`，手动切到该集也可直接使用已排队的播放项。关闭自动连播后仍可预加载供手动切集。
- 按平均码率估算约 6 秒的开头，最多先取 4 MB。然后依次补齐当前集和后续剧集，预取每次只读一个块。暂停、拖动或缓冲不足时停止发起后续预取，已开始的有界读取可以完成。网络失败后预加载自动退避重试。
- 默认保留上一集并预取后续 3 集，Wi-Fi 和蜂窝网络设置相同。切集复用正在解析的任务、资源加载器和磁盘分块，旧剧集超出回看范围后取消请求并释放未被其他播放器占用的目录。磁盘不足时优先保证当前播放，无法持久化的分块不计入完整预加载。
- 暂停到后台时保留已完整预加载的内容。退出播放页会关闭资源加载器，清理缓存时保护仍在使用的目录。断网续播仅面向同一播放会话，无需在磁盘持久化播放地址、身份或密钥。

目前覆盖普通、非碎片化 MP4 和全样本 AES-CTR CENC。碎片化封装、子样本/模式加密和不支持分段读取的服务器暂不支持。下载地址刷新仍由现有播放重试逻辑重新取链。

## 验证

`bash scripts/test-player-session.sh` 验证队列切换、手动上滑复用、三集预加载、断网回看、调整集数和回收。

`bash scripts/test-progressive.sh` 在本地生成真实 H.264 视频并按 CENC 加密，以完整解密结果作为独立对照。验证首帧先于整集完成、真实 AVPlayer 起播和跳播、跨块/跨样本读取、IV 宽度、缓存复用与损坏、暂停/取消、HTTP 范围响应边界，以及模拟断网后真实 AVQueuePlayer 自动切集出画。无需访问外部网络。

`bash scripts/test-progressive-live.sh --live` 使用真实匿名内容接口和视频 CDN，记录首帧的网络字节数并验证音视频解码；不输出实际视频地址、身份或密钥。

Apple 接口约定：

- [AVAssetResourceLoadingDataRequest](https://developer.apple.com/documentation/avfoundation/avassetresourceloadingdatarequest)：允许增量回复，按 currentOffset 继续，不能提前结束请求。
- [requestsAllDataToEndOfResource](https://developer.apple.com/documentation/avfoundation/avassetresourceloadingdatarequest/requestsalldatatoendofresource)：为 true 时忽略 requestedLength，持续回复到实际末尾或取消。
- [contentInformationRequest](https://developer.apple.com/documentation/avfoundation/avassetresourceloadingcontentinformationrequest)：声明 MP4 UTI、实际总长度和字节范围能力。

# sing-box-yes

方便快捷的安装、管理sing-box

# 一键安装  
```
bash <(curl -Ls https://raw.githubusercontent.com/TingTing1990/sing-box-yes/master/install.sh)
```    
执行后会自行显示管理菜单，通过菜单选项`1`将会自动安装最新release版本。与此同时，你也可以通过`sing-box install`来安装最新版本    

如果你想安装某个特定版本(包括Pre-release),请使用以下命令,将`1.14.7`替换为特定版本号即可    
```
bash <(curl -Ls https://raw.githubusercontent.com/TingTing1990/sing-box-yes/master/install.sh) install 1.14.7
```  
如果在安装后想更新到最新的release版本,且保留原有的配置文件,请使用如下命令或通过菜单选项`2`进行更新  
```
sing-box update 
```
如果在安装后想更新到某个特定版本(包括Pre-release),且保留原有的配置文件,请使用如下命令进行更新,将`1.14.7`替换为特定版本号即可
```
sing-box update 1.14.7
```
# 快捷方式
在服务器command line内输入sing-box回车即可进入管理菜单,当前菜单内容如下所示：  

```
  sing-box-v0.1.1 管理脚本
  0. 退出脚本
————————————————
  1. 安装 sing-box 服务
  2. 更新 sing-box 核心
  3. 卸载 sing-box 服务
  4. 启动 sing-box 服务
  5. 停止 sing-box 服务
  6. 重启 sing-box 服务
  7. 查看 sing-box 状态
  8. 查看 sing-box 日志（Ctrl+C 返回）
  9. 清除 sing-box 日志
  A. 检查 sing-box 配置
————————————————
  B. 设置 sing-box 开机自启
  C. 取消 sing-box 开机自启
  D. 设置 sing-box 定时清除日志
  E. 取消 sing-box 定时清除日志

[INF] 版本信息:sing-box version 1.15.0-alpha.16

Environment: go1.27.4 linux/amd64
Tags: with_quic,with_dhcp,with_wireguard,with_utls,with_acme,with_clash_api,with_tailscale,with_ccm,with_ocm,with_cloudflared,with_naive_outbound,with_usbip,with_openvpn,with_openconnect,badlinkname,tfogo_checklinkname0,with_purego
Revision: 21ce047e1941eddc15f3bb99e77f99f3163a1f05
CGO: disabled
[INF] sing-box状态: 已运行
[INF] sing-box是否开机自启: 是
[INF] #####################
[INF] 进程ID:2658667
[INF] 运行时长：Wed 2026-12-02 20:31:42 CST; 29min ago
[INF] 内存占用:57568 kB
[INF] #####################
[INF] 配置文件路径:/usr/local/etc/sing-box/config.json
[INF] 可执行文件路径:/usr/local/bin/sing-box   

```   
如果你厌倦了频繁输入数字,脚本也提供了一些快捷命令,具体如下：  
```
  sing-box              - 显示快捷菜单 (功能更多)  
  sing-box start        - 启动 sing-box服务  
  sing-box stop         - 停止 sing-box服务  
  sing-box restart      - 重启 sing-box服务  
  sing-box status       - 查看 sing-box 状态  
  sing-box enable       - 设置 sing-box 开机自启  
  sing-box disable      - 取消 sing-box 开机自启  
  sing-box log          - 查看 sing-box 日志  
  sing-box clear        - 清除 sing-box 日志  
  sing-box update       - 更新 sing-box 服务  
  sing-box install      - 安装 sing-box 服务  
  sing-box uninstall    - 卸载 sing-box 服务  
```

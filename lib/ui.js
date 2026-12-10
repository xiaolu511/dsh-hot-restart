/* ============================================================================
 * dsh-hot-restart :: Client half (browser side)
 * ----------------------------------------------------------------------------
 * 只做一件事：放一个显眼的按钮，点它 → 确认 → 热重启 DSH。
 * 位置：Windows 桌面壳里在右上角「最小化」左边；纯浏览器里退回左下角。
 * 没有拖动、没有菜单、没有轮询、没有位置记忆。
 *
 * 由宿主半区通过 index-inject 的结构化行注入（<script src="/dsh-hot-restart/ui.js">），
 * 不依赖任何构建步骤或客户端插件运行时。
 *
 *   GET  /dsh-hot-restart/status.json   状态（外壳 PID / 端口 / 能否重启）——加载时问一次
 *   POST /dsh-hot-restart/restart       发起热重启（关闭外壳，助手自动重新拉起）
 *   GET  /dsh-hot-restart/ui.js         本文件
 * ========================================================================== */
(function () {
  'use strict'

  if (window.__DSH_HOT_RESTART_UI__) return
  window.__DSH_HOT_RESTART_UI__ = true

  var API = '/dsh-hot-restart'
  var VERSION = '0.3.20'
  var PENDING_KEY = 'dsh-hot-restart:pending'
  var SHOWN_KEY = 'dsh-hot-restart:report-shown' // 已经提示过位置的报告，跨刷新去重
  var MODE_KEY = 'dsh-hot-restart:display-mode' // 'normal' 普通 / 'compact' 简洁（只剩图标）
  var Z_BTN = 2147482000
  var Z_MODAL = 2147482200

  var ICON =
    '<svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true">'
    + '<path fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" '
    + 'd="M20 12a8 8 0 1 1-2.34-5.66M20 4v5h-5"/></svg>'

  var CSS = [
    // 位置：浏览器形态默认在主区域左下角（左侧留出侧边栏宽度），小鲸鱼在右下角，互不遮挡。
    // Windows 桌面壳例外——窗口有 40px 标题栏（html[data-windows-titlebar]），
    // 按钮改到右上角、原生「最小化」按钮的左边（见下面那条覆盖规则）。
    '#dsh-hr-btn{--dsh-hr-fill:#4d6bfe;position:fixed;left:calc(var(--dsh-windows-sidebar-width, 280px) + 16px);bottom:14px;z-index:' + Z_BTN + ';',
    'display:inline-flex;align-items:center;gap:7px;height:34px;padding:0 15px 0 12px;border:0;border-radius:9px;box-sizing:border-box;',
    'background:var(--dsh-hr-fill);color:#fff;cursor:pointer;',
    'font:600 13px/1 "Segoe UI",system-ui,-apple-system,"Microsoft YaHei",sans-serif;letter-spacing:.2px;',
    'box-shadow:0 6px 18px rgba(41,72,220,.32),0 1px 3px rgba(0,0,0,.18);',
    'user-select:none;-webkit-user-select:none;',
    'transition:filter .15s ease,box-shadow .15s ease,transform .06s ease}',
    // 桌面壳：窗口按钮由 Electron titleBarOverlay 绘制，宽度固定为三个 46px = 138px。
    // 右偏移 138 + 8，让按钮右缘停在「最小化」左边 8px；全屏时标题栏消失，保持左下角。
    'html[data-windows-titlebar]:not([data-fullscreen]) #dsh-hr-btn{left:auto;right:146px;top:6px;bottom:auto;',
    'height:28px;padding:0 12px 0 10px;border-radius:7px;font-size:12px;gap:6px;',
    'box-shadow:0 2px 8px rgba(41,72,220,.28);-webkit-app-region:no-drag}',
    // 简洁模式（2026-12-10）：有用户嫌蓝色按钮太抢眼。这个模式只留那个圆形箭头图标，
    // 背景透明、无阴影，和右上角三个原生窗口按钮并排；鼠标悬停才淡淡浮一层底色。
    '#dsh-hr-btn[data-mode="compact"]{width:30px;height:26px;padding:0;gap:0;justify-content:center;border-radius:6px;',
    'background:transparent;color:var(--dsw-alias-label-primary,#1f2937);border:1px solid transparent;box-shadow:none}',
    '#dsh-hr-btn[data-mode="compact"] .dsh-hr-btn-label{display:none}',
    '#dsh-hr-btn[data-mode="compact"]:hover{background:rgba(128,128,128,.2);filter:none;box-shadow:none}',
    'body[data-ds-dark-theme] #dsh-hr-btn[data-mode="compact"]{--dsh-hr-fill:transparent;background:transparent;',
    'border-color:transparent;color:var(--dsw-alias-label-primary,#e5e7eb);box-shadow:none}',
    '#dsh-hr-btn[data-mode="compact"][data-state="busy"]{color:#d97706;background:transparent}',
    '#dsh-hr-btn[data-mode="compact"][data-state="blocked"]{color:#9ca3af;background:transparent}',
    // 标题栏里：贴在原生「最小化」左边，比普通模式更窄更矮，视觉上就是第四个图标按钮
    'html[data-windows-titlebar]:not([data-fullscreen]) #dsh-hr-btn[data-mode="compact"]{top:7px;right:144px;height:26px;-webkit-app-region:no-drag}',
    '#dsh-hr-btn:hover{filter:brightness(1.08);box-shadow:0 8px 22px rgba(41,72,220,.42),0 1px 3px rgba(0,0,0,.2)}',
    '#dsh-hr-btn:active{transform:translateY(1px)}',
    '#dsh-hr-btn:focus-visible{outline:2px solid #fff;outline-offset:2px}',
    // 深色模式：`--dsw-alias-brand-primary` 在深色主题下是**浅色**，照用会变成白底白字（就是他截图那样）。
    // 所以这里不走 token，显式给深蓝 + 一圈浅描边，保证白字始终压得住。
    'body[data-ds-dark-theme] #dsh-hr-btn{--dsh-hr-fill:#1e3a8a;border:1px solid rgba(255,255,255,.16);',
    'box-shadow:0 6px 18px rgba(0,0,0,.5),0 1px 3px rgba(0,0,0,.35)}',
    'body[data-ds-dark-theme] #dsh-hr-btn:hover{box-shadow:0 8px 22px rgba(0,0,0,.58),0 1px 3px rgba(0,0,0,.4)}',
    '#dsh-hr-btn[data-state="busy"]{--dsh-hr-fill:#c2740a;box-shadow:0 6px 18px rgba(180,120,0,.32)}',
    'body[data-ds-dark-theme] #dsh-hr-btn[data-state="busy"]{--dsh-hr-fill:#a35a06}',
    '#dsh-hr-btn[data-state="blocked"]{--dsh-hr-fill:#8b93a1;box-shadow:0 4px 12px rgba(0,0,0,.18)}',
    'body[data-ds-dark-theme] #dsh-hr-btn[data-state="blocked"]{--dsh-hr-fill:#4b5563}',
    '#dsh-hr-btn svg{flex:0 0 auto}',
    '#dsh-hr-btn .dsh-hr-btn-label{white-space:nowrap}',

    '.dsh-hr-mask{position:fixed;inset:0;z-index:' + Z_MODAL + ';display:flex;align-items:center;justify-content:center;',
    'background:rgba(15,17,22,.42);-webkit-backdrop-filter:blur(2px);backdrop-filter:blur(2px);',
    'font:13px/1.5 "Segoe UI",system-ui,-apple-system,"Microsoft YaHei",sans-serif;color:var(--dsw-alias-label-primary,#111827)}',
    '.dsh-hr-dialog{width:min(420px,92vw);padding:18px 18px 14px;border-radius:12px;box-sizing:border-box;',
    'background:var(--dsw-alias-bg-layer-1,#fff);border:1px solid var(--dsw-alias-border-l1,rgba(128,128,128,.28));',
    'box-shadow:0 24px 60px rgba(0,0,0,.3)}',
    '.dsh-hr-dialog h3{margin:0 0 8px;font-size:15px}',
    '.dsh-hr-dialog p{margin:0 0 10px;color:var(--dsw-alias-label-secondary,#4b5563);white-space:pre-wrap}',
    '.dsh-hr-actions{display:flex;justify-content:flex-end;gap:8px;margin-top:6px}',
    '.dsh-hr-act{border:1px solid var(--dsw-alias-border-l2,rgba(128,128,128,.4));background:transparent;color:inherit;',
    'font:inherit;padding:6px 14px;border-radius:7px;cursor:pointer}',
    '.dsh-hr-act:hover{background:rgba(128,128,128,.12)}',
    '.dsh-hr-act[data-primary="1"]{border-color:transparent;background:#4d6bfe;color:#fff}',
    '.dsh-hr-act[data-primary="1"]:hover{filter:brightness(1.06)}',
    'body[data-ds-dark-theme] .dsh-hr-act[data-primary="1"]{background:#1e3a8a}',

    '.dsh-hr-overlay{position:fixed;inset:0;z-index:' + Z_MODAL + ';display:flex;align-items:center;justify-content:center;',
    'background:rgba(15,17,22,.55);-webkit-backdrop-filter:blur(3px);backdrop-filter:blur(3px);',
    'font:13px/1.6 "Segoe UI",system-ui,-apple-system,"Microsoft YaHei",sans-serif;color:#fff;text-align:center}',
    '.dsh-hr-overlay .dsh-hr-spin{width:26px;height:26px;margin:0 auto 12px;border-radius:50%;',
    'border:3px solid rgba(255,255,255,.25);border-top-color:#fff;animation:dsh-hr-spin .9s linear infinite}',
    '@keyframes dsh-hr-spin{to{transform:rotate(360deg)}}',

    '.dsh-hr-toast{position:fixed;z-index:' + Z_MODAL + ';left:calc(var(--dsh-windows-sidebar-width, 280px) + 16px);bottom:58px;',
    'max-width:min(420px,90vw);padding:9px 13px;border-radius:8px;box-sizing:border-box;',
    'border:1px solid var(--dsw-alias-border-l1,rgba(128,128,128,.28));background:var(--dsw-alias-bg-overlay,#fff);',
    'box-shadow:0 10px 26px rgba(0,0,0,.18);color:var(--dsw-alias-label-primary,#111827);',
    // 渐入/渐出（2026-12-10 主人要求）：先透明+上移 4px，加 .is-in 走进场，移除前加 .is-out 走退场
    'opacity:0;transform:translateY(-4px);transition:opacity .16s ease,transform .16s ease;',
    'font:12px/1.5 "Segoe UI",system-ui,-apple-system,"Microsoft YaHei",sans-serif;white-space:pre-wrap}',
    '.dsh-hr-toast.is-in{opacity:1;transform:translateY(0)}',
    '.dsh-hr-toast.is-out{opacity:0;transform:translateY(-4px)}',

    // 按钮右键菜单
    '.dsh-hr-menu{position:fixed;z-index:' + Z_MODAL + ';min-width:230px;padding:4px;border-radius:10px;box-sizing:border-box;',
    'border:1px solid var(--dsw-alias-border-l1,rgba(128,128,128,.28));background:var(--dsw-alias-bg-overlay,#fff);',
    'box-shadow:0 12px 30px rgba(0,0,0,.22);font:12px/1.4 "Segoe UI",system-ui,-apple-system,"Microsoft YaHei",sans-serif}',
    '.dsh-hr-menu-item{display:block;width:100%;text-align:left;padding:7px 10px;border:0;border-radius:7px;cursor:pointer;',
    'background:transparent;color:var(--dsw-alias-label-primary,#111827)}',
    '.dsh-hr-menu-item:hover{background:var(--dsw-alias-bg-layer-1,rgba(128,128,128,.14))}',
    '.dsh-hr-menu-label{display:block;font-weight:500}',
    '.dsh-hr-menu-hint{display:block;margin-top:1px;opacity:.6;font-size:11px}',

    // 自检进度卡片（屏幕正中；仍然是张小卡片，不是全屏遮罩）
    '.dsh-hr-card{position:fixed;z-index:' + Z_MODAL + ';left:50%;top:50%;transform:translate(-50%,-50%);',
    'width:340px;padding:14px 16px;',
    'border-radius:12px;box-sizing:border-box;border:1px solid var(--dsw-alias-border-l1,rgba(128,128,128,.28));',
    'background:var(--dsw-alias-bg-overlay,#fff);box-shadow:0 16px 40px rgba(0,0,0,.28);',
    'color:var(--dsw-alias-label-primary,#111827);font:12px/1.6 "Segoe UI",system-ui,"Microsoft YaHei",sans-serif}',
    '.dsh-hr-card-title{font-size:13px;font-weight:600}',
    '.dsh-hr-card-line{margin-top:2px;opacity:.9}',
    '.dsh-hr-card-hint{margin-top:6px;opacity:.7;font-size:11px}',
    '.dsh-hr-card-row{margin-top:10px;text-align:right}',
    '.dsh-hr-card-btn{font:12px "Microsoft YaHei","Segoe UI",sans-serif;padding:5px 12px;border-radius:7px;',
    'border:1px solid var(--dsw-alias-border-l1,rgba(128,128,128,.35));background:transparent;cursor:pointer;',
    'color:var(--dsw-alias-label-primary,#111827)}',
    '.dsh-hr-card-btn:hover{background:var(--dsw-alias-bg-layer-1,rgba(128,128,128,.14))}',
    '.dsh-hr-track{margin:10px 0 6px;height:8px;border-radius:5px;background:var(--dsw-alias-bg-layer-1,rgba(128,128,128,.22));overflow:hidden}',
    '.dsh-hr-fill{height:100%;width:0%;border-radius:5px;background:var(--dsw-alias-brand-primary,#2563eb);transition:width .3s ease}',
  ].join('')

  var dom = { btn: null, label: null, mask: null, overlay: null, toast: null, menu: null,
    progress: null, progressFill: null, progressText: null, progressStartedAt: 0 }
  var busy = false
  var canRestart = null // null=未知，true/false=已确认
  var reason = ''
  var detect = null // 宿主报回来的识别细节，用于用户回报诊断
  var runningVersion = '' // 宿主此刻真正在跑的模块版本
  var restartRequired = false // 磁盘上的版本与运行中的版本不一致
  var reportShown = '' // 已经提示过位置的诊断报告，别重复弹
  var diagnoseRequestedAt = 0 // 本次自检是什么时候发起的
  // 显示方式：普通（蓝底 + 文字）或简洁（只剩图标、背景透明）。存在本机 localStorage，刷新后保持。
  var currentMode = lsGet(MODE_KEY) === 'compact' ? 'compact' : 'normal'

  function el(tag, className, text) {
    var node = document.createElement(tag)
    if (className) node.className = className
    if (text !== undefined && text !== null) node.textContent = text
    return node
  }

  function lsGet(key) {
    try { return window.localStorage.getItem(key) } catch (e) { return null }
  }
  function lsSet(key, value) {
    try { window.localStorage.setItem(key, value) } catch (e) { /* 忽略 */ }
  }
  function lsDel(key) {
    try { window.localStorage.removeItem(key) } catch (e) { /* 忽略 */ }
  }
  function jsonGet(key) {
    var raw = lsGet(key)
    if (!raw) return null
    try { return JSON.parse(raw) } catch (e) { return null }
  }

  /* ------------------------------------------------------------------ 按钮 */

  function renderButton() {
    if (!dom.btn) return
    dom.btn.dataset.state = busy ? 'busy' : (canRestart === false ? 'blocked' : 'ready')
    dom.btn.dataset.mode = currentMode
    dom.label.textContent = busy ? '正在重启…' : '热重启 DSH'
    var tip = ['点一下热重启 DSH：关闭并自动重新打开（运行中的任务会中断）', '版本 v' + VERSION]
    if (canRestart === false) tip.push('当前不可用：' + reason)
    if (canRestart === true) tip.push('已就绪：桌面壳 / 宿主都识别到了')
    if (restartRequired) tip.push(pendingUpgradeLine())
    dom.btn.title = tip.join('\n')
  }

  // 装完新版本但没重启 DSH 时，宿主跑的还是旧模块 —— 这是最容易让人误会的一种情况
  function pendingUpgradeLine() {
    return '已安装 v' + VERSION + '，运行中的宿主还是 v' + runningVersion + '：重启一次 DSH 才会生效'
  }

  /* ------------------------------------------------------- 显示方式切换 */

  // 简洁模式：只显示那个圆形箭头，背景透明、跟窗口按钮并排。
  // 用户嫌蓝色按钮太抢眼时用它；存在本机 localStorage，刷新/重启页面后保持。
  function setMode(mode, quiet) {
    currentMode = mode === 'compact' ? 'compact' : 'normal'
    lsSet(MODE_KEY, currentMode)
    renderButton()
    if (!quiet) {
      toast(currentMode === 'compact'
        ? '已切到简洁模式：只显示图标，右键还能切回来'
        : '已切回普通模式：蓝色按钮 + 文字')
    }
  }

  function toggleMode() {
    setMode(currentMode === 'compact' ? 'normal' : 'compact')
  }

  function buildButton() {
    var btn = el('button')
    btn.id = 'dsh-hr-btn'
    btn.type = 'button'
    btn.setAttribute('aria-label', '热重启 DSH（右键有菜单）')
    btn.innerHTML = ICON
    var label = el('span', 'dsh-hr-btn-label', '热重启 DSH')
    btn.appendChild(label)
    btn.addEventListener('click', onClick)
    btn.addEventListener('contextmenu', function (event) {
      event.preventDefault()
      event.stopPropagation()
      openMenu(event)
    })
    document.body.appendChild(btn)
    dom.btn = btn
    dom.label = label
    renderButton()
  }

  /* ------------------------------------------------------- 按钮右键菜单 */

  function closeMenu() {
    closeMenuListeners()
    if (dom.menu && dom.menu.parentNode) dom.menu.parentNode.removeChild(dom.menu)
    dom.menu = null
  }

  function openMenu(event) {
    closeMenu()
    var menu = el('div', 'dsh-hr-menu')
    var items = [
      {
        label: currentMode === 'compact' ? '切换为普通模式' : '切换为简洁模式',
        hint: currentMode === 'compact' ? '蓝色按钮 + 文字' : '只留图标，背景透明，跟窗口按钮并排',
        run: toggleMode,
      },
      { label: '自检并生成诊断报告', hint: '只读排查，报告写到桌面', run: runSelfCheck },
      { label: '复制诊断信息', hint: '把状态信息复制到剪贴板', run: copyDiagnostics },
      { label: '查看版本', hint: '插件与宿主版本', run: showVersions },
    ]
    items.forEach(function (item) {
      var row = el('button', 'dsh-hr-menu-item')
      row.type = 'button'
      row.appendChild(el('span', 'dsh-hr-menu-label', item.label))
      row.appendChild(el('span', 'dsh-hr-menu-hint', item.hint))
      row.addEventListener('click', function () {
        closeMenu()
        item.run()
      })
      menu.appendChild(row)
    })
    document.body.appendChild(menu)
    // 贴着按钮弹出来，尽量不出界
    var rect = dom.btn.getBoundingClientRect()
    var width = menu.offsetWidth || 240
    var height = menu.offsetHeight || 120
    var left = Math.max(8, Math.min(rect.left, window.innerWidth - width - 8))
    var top = rect.top - height - 8
    if (top < 8) top = Math.min(window.innerHeight - height - 8, rect.bottom + 8)
    menu.style.left = left + 'px'
    menu.style.top = top + 'px'
    dom.menu = menu
    setTimeout(function () {
      document.addEventListener('pointerdown', onMenuOutside, true)
      document.addEventListener('keydown', onMenuKey, true)
    }, 0)
  }

  function onMenuOutside(event) {
    if (dom.menu && !dom.menu.contains(event.target)) closeMenu()
  }

  function onMenuKey(event) {
    if (event.key === 'Escape') closeMenu()
  }

  function closeMenuListeners() {
    document.removeEventListener('pointerdown', onMenuOutside, true)
    document.removeEventListener('keydown', onMenuKey, true)
  }

  function showVersions() {
    dialog('版本', [
      '插件代码版本 v' + VERSION,
      '运行中的宿主 v' + (runningVersion || VERSION),
      restartRequired ? pendingUpgradeLine() : '磁盘版本与运行版本一致',
      '',
      '页面地址 ' + location.origin,
    ], [{ label: '知道了', primary: true, onClick: function () {} }])
  }

  // 自检：宿主在后台启动 tools/diagnose.ps1，并把每一步进度写进一个文件；
  // 本页读出来画成进度条 —— 用户在页面上点的自检，就在页面上看得见它在动。
  function runSelfCheck(trigger) {
    diagnoseRequestedAt = Date.now()
    return fetch(API + '/diagnose', {
      method: 'POST',
      credentials: 'same-origin',
      headers: { accept: 'application/json', 'x-dsh-hot-restart': '1', 'x-dsh-hot-restart-trigger': trigger || 'user-request' },
    })
      .then(function (response) { return response.json().catch(function () { return {} }) })
      .then(function (result) {
        if (result && result.ok) {
          showProgressCard()
          watchProgress()
        } else {
          toast('自检没能启动：' + String((result && result.error) || '宿主拒绝了请求'), 9000)
        }
        return result
      })
      .catch(function (error) {
        toast('自检没能启动：' + String((error && error.message) || error), 9000)
        return null
      })
  }

  /* --------------------------------------------------- 自检进度（小弹窗） */
  // 刻意**不做全屏遮罩**：自检是只读的，不该把用户从正在看的东西上赶走。
  // 右下角一个小卡片，带进度条和「取消」，跑完自己消失。

  function showProgressCard() {
    if (dom.progress) return
    var card = el('div', 'dsh-hr-card')
    var title = el('div', 'dsh-hr-card-title', '正在自检…')
    card.appendChild(title)
    var track = el('div', 'dsh-hr-track')
    var fill = el('div', 'dsh-hr-fill')
    track.appendChild(fill)
    card.appendChild(track)
    var line = el('div', 'dsh-hr-card-line', '正在启动自检脚本…')
    card.appendChild(line)
    var hint = el('div', 'dsh-hr-card-hint', '全程只读：不会关闭、不会重启 DSH。')
    card.appendChild(hint)
    var row = el('div', 'dsh-hr-card-row')
    var btnCancel = el('button', 'dsh-hr-card-btn', '取消自检')
    btnCancel.type = 'button'
    btnCancel.addEventListener('click', cancelSelfCheck)
    row.appendChild(btnCancel)
    card.appendChild(row)
    document.body.appendChild(card)
    dom.progress = card
    dom.progressFill = fill
    dom.progressText = line
    dom.progressHint = hint
    dom.progressTitle = title
    dom.progressStartedAt = Date.now()
    dom.progressStuckShown = false
  }

  function updateProgressCard(info) {
    if (!dom.progress) return
    var seconds = Math.round((Date.now() - dom.progressStartedAt) / 1000)
    if (info && info.done) {
      dom.progressTitle.textContent = '自检完成 ✓'
      dom.progressFill.style.width = '100%'
      dom.progressText.textContent = '报告已生成，用了 ' + seconds + ' 秒'
      if (dom.progressHint) dom.progressHint.textContent = '报告会写到桌面并用记事本打开。'
      return
    }
    if (info && info.step > 0) {
      var pct = Math.max(8, Math.round(info.step / info.total * 100))
      dom.progressFill.style.width = pct + '%'
      dom.progressText.textContent = '第 ' + info.step + '/' + info.total + ' 步：' + info.label + '（' + seconds + ' 秒）'
      return
    }
    dom.progressText.textContent = '正在启动自检脚本…（' + seconds + ' 秒）'
    // 十几秒还一步没走：多半被安全软件挂住了（授权窗口没弹到用户面前）。
    // 这时候说清楚 + 给条手动路，比让用户干等强。
    if (!dom.progressStuckShown && seconds >= 12) {
      dom.progressStuckShown = true
      dom.progressTitle.textContent = '自检好像被拦住了 ✗'
      if (dom.progressHint) {
        dom.progressHint.textContent = '脚本起来了但一步都没走，常见原因是安全软件把它挂住了。'
          + '可以双击插件目录里的 tools\\diagnose.cmd 手动跑一次，那样授权窗口会正常弹出来。'
      }
    }
  }

  function hideProgressCard() {
    if (dom.progress && dom.progress.parentNode) dom.progress.parentNode.removeChild(dom.progress)
    dom.progress = null
    dom.progressFill = null
    dom.progressText = null
    dom.progressHint = null
    dom.progressTitle = null
  }

  function cancelSelfCheck() {
    if (progressWatch) { clearInterval(progressWatch); progressWatch = null }
    fetch(API + '/diagnose/cancel', {
      method: 'POST',
      credentials: 'same-origin',
      headers: { accept: 'application/json', 'x-dsh-hot-restart': '1' },
    })
      .then(function () { toast('已取消自检，那个脚本进程也收掉了。', 6000) })
      .catch(function () { toast('已取消（宿主没回应，脚本可能已经自己退出了）', 6000) })
    hideProgressCard()
  }

  // 每 700 毫秒问一次进度；跑完就收起卡片，路径由 noteDiagnoseReport 负责提示
  var progressWatch = null
  function watchProgress() {
    if (progressWatch) return
    var tries = 0
    progressWatch = setInterval(function () {
      tries += 1
      fetch(API + '/status.json', { credentials: 'same-origin', headers: { accept: 'application/json' } })
        .then(function (r) { return r.json() })
        .then(function (payload) {
          var info = payload && payload.diagnoseProgress
          updateProgressCard(info)
          if (info && info.done) {
            clearInterval(progressWatch)
            progressWatch = null
            setTimeout(function () {
              hideProgressCard()
              refreshStatus()
            }, 1600)
          }
        })
        .catch(function () { })
      if (tries >= 200) { // 约两分半还没结束：别再挂着
        clearInterval(progressWatch)
        progressWatch = null
        hideProgressCard()
        toast('自检跑得比预期久，卡片先收起来了。也可以双击插件目录里的 tools\\diagnose.cmd 手动跑。', 12000)
      }
    }, 700)
  }

  // 重启失败时自动跑一次自检（一次页面生命周期只跑一次，别刷屏）
  var autoDiagnosed = false
  function autoDiagnose(why) {
    if (autoDiagnosed) return
    autoDiagnosed = true
    runSelfCheck(why)
  }

  function onClick() {
    if (busy) return
    if (canRestart === false) {
      // 按钮不可用时也自动自检一次：用户点它就是想解决问题
      autoDiagnose('button-blocked')
      var lines = []
      // 最常见的误会：装完了没重启，宿主还在跑旧模块
      if (restartRequired) {
        lines.push(pendingUpgradeLine())
        lines.push('先重启一次 DSH，按钮多半就正常了。')
        lines.push('')
      }
      lines.push('原因代码：' + (reason || 'unknown'))
      if (detect) {
        if (detect.parentName) lines.push('父进程：' + detect.parentName + '  pid ' + detect.parentPid)
        if (detect.parentExe) lines.push('父进程 exe：' + detect.parentExe)
        if (detect.hostExe) lines.push('宿主 exe：' + detect.hostExe)
      }
      lines.push('')
      lines.push('已经自动开始自检：十几秒后会在页面上给出报告路径。')
      lines.push('用的是桌面客户端：把那份报告（或「复制诊断信息」的内容）发给作者就行。')
      lines.push('是在浏览器里直接打开 DSH：这个按钮本来就不能用，用浏览器自己的刷新即可。')
      dialog('现在无法热重启', lines, [
        { label: '再自检一次', onClick: function () { runSelfCheck('user-request') } },
        { label: '复制诊断信息', onClick: copyDiagnostics },
        { label: '知道了', primary: true, onClick: function () {} },
      ])
      return
    }
    confirm()
  }

  function writeClipboard(text) {
    try {
      if (navigator.clipboard && navigator.clipboard.writeText) {
        return navigator.clipboard.writeText(text).then(function () { return true }, function () { return false })
      }
    } catch (e) { /* 落到兜底 */ }
    try {
      var area = el('textarea')
      area.value = text
      area.style.position = 'fixed'
      area.style.opacity = '0'
      document.body.appendChild(area)
      area.select()
      var ok = document.execCommand('copy')
      document.body.removeChild(area)
      return Promise.resolve(!!ok)
    } catch (e2) { return Promise.resolve(false) }
  }

  function copyDiagnostics() {
    fetch(API + '/status.json', { credentials: 'same-origin', headers: { accept: 'application/json' } })
      .then(function (response) { return response.json() })
      .then(function (payload) {
        var text = 'dsh-hot-restart 诊断信息\n' + new Date().toISOString() + '\n'
          + navigator.userAgent + '\n\n' + JSON.stringify(payload, null, 2)
        return writeClipboard(text)
      })
      .then(function (ok) {
        toast(ok ? '诊断信息已复制，直接发给作者' : '复制失败，请手动抄下原因代码：' + (reason || 'unknown'), 9000)
      })
      .catch(function () {
        toast('复制失败，请手动抄下原因代码：' + (reason || 'unknown'), 9000)
      })
  }

  /* --------------------------------------------------------------- 弹层 */

  function closeModal() {
    if (dom.mask && dom.mask.parentNode) dom.mask.parentNode.removeChild(dom.mask)
    dom.mask = null
  }

  function dialog(title, bodyParts, buttons) {
    closeModal()
    var mask = el('div', 'dsh-hr-mask')
    var box = el('div', 'dsh-hr-dialog')
    box.appendChild(el('h3', null, title))
    for (var i = 0; i < bodyParts.length; i++) box.appendChild(el('p', null, bodyParts[i]))
    var actions = el('div', 'dsh-hr-actions')
    for (var j = 0; j < buttons.length; j++) {
      ;(function (spec) {
        var button = el('button', 'dsh-hr-act', spec.label)
        button.type = 'button'
        if (spec.primary) button.dataset.primary = '1'
        button.addEventListener('click', function () {
          closeModal()
          spec.onClick()
        })
        actions.appendChild(button)
      })(buttons[j])
    }
    box.appendChild(actions)
    mask.appendChild(box)
    mask.addEventListener('pointerdown', function (event) { if (event.target === mask) closeModal() })
    document.body.appendChild(mask)
    dom.mask = mask
  }

  function confirm() {
    dialog('热重启 DSH？', [
      '将立即关闭 DSH（Electron 外壳 + 宿主进程），随后由重启助手自动重新打开。',
      '正在运行的任务会被中断；会话与项目文件都已落盘，重新打开后可继续。',
      '预计 5–15 秒后窗口重新出现。',
    ], [
      { label: '取消', onClick: function () {} },
      { label: '立即热重启', primary: true, onClick: startRestart },
    ])
  }

  function hideOverlay() {
    if (dom.overlay && dom.overlay.parentNode) dom.overlay.parentNode.removeChild(dom.overlay)
    dom.overlay = null
  }

  function showOverlay() {
    if (dom.overlay) return
    var overlay = el('div', 'dsh-hr-overlay')
    var box = el('div')
    box.appendChild(el('div', 'dsh-hr-spin'))
    var title = el('div', null, '正在热重启 DSH…')
    title.style.fontWeight = '600'
    title.style.fontSize = '15px'
    box.appendChild(title)
    var hint = el('div', null, '外壳正在退出，重启助手会稍后自动拉起新实例。\n若 20 秒后窗口仍未恢复，请手动重新打开 DSH。')
    hint.style.marginTop = '8px'
    hint.style.opacity = '.85'
    box.appendChild(hint)
    overlay.appendChild(box)
    document.body.appendChild(overlay)
    dom.overlay = overlay
  }

  // 提示条默认停留 2.4 秒（2026-12-10 主人说原来 4 秒太长、看着碍事）
  var TOAST_MS = 2400
  var TOAST_FADE_MS = 180

  function toast(text, ms) {
    try {
      if (dom.toast && dom.toast.parentNode) dom.toast.parentNode.removeChild(dom.toast)
      var node = el('div', 'dsh-hr-toast', text)
      document.body.appendChild(node)
      placeToast(node)
      // 渐入：先挂上去让浏览器算一次初始样式，下一帧再加 .is-in 才会走 transition
      requestAnimationFrame(function () { node.classList.add('is-in') })
      dom.toast = node
      var life = ms || TOAST_MS
      var drop = function () {
        if (node.parentNode) node.parentNode.removeChild(node)
        if (dom.toast === node) dom.toast = null
      }
      setTimeout(function () {
        if (dom.toast !== node) return
        node.classList.add('is-out')            // 渐出
        setTimeout(function () {
          if (dom.toast === node) drop()
          else if (node.parentNode) node.parentNode.removeChild(node)
        }, TOAST_FADE_MS)
      }, life)
    } catch (e) { /* 忽略 */ }
  }

  // 提示条跟着按钮走（2026-12-10 主人指出）：CSS 里原本把它钉在左下角，
  // 那是普通模式按钮的位置；简洁模式下按钮跑到标题栏右上角，提示却还留在左下角，
  // 看起来像在说别的东西。现在按按钮的实时位置摆，靠右时右缘对齐，一律贴在按钮下方。
  function placeToast(node) {
    if (!dom.btn) return
    var rect = dom.btn.getBoundingClientRect()
    var width = node.offsetWidth || 240
    var height = node.offsetHeight || 36
    var left = rect.right - width
    left = Math.max(8, Math.min(left, window.innerWidth - width - 8))
    var top = rect.bottom + 8
    if (top + height > window.innerHeight - 8) top = Math.max(8, rect.top - height - 8)
    node.style.left = left + 'px'
    node.style.right = 'auto'
    node.style.top = top + 'px'
    node.style.bottom = 'auto'
  }

  /* --------------------------------------------------------------- 重启 */

  function startRestart() {
    busy = true
    renderButton()
    var requestedAt = Date.now()
    lsSet(PENDING_KEY, JSON.stringify({ at: requestedAt }))
    showOverlay()
    fetch(API + '/restart', {
      method: 'POST',
      credentials: 'same-origin',
      headers: { 'content-type': 'application/json', 'x-dsh-hot-restart': '1' },
      body: JSON.stringify({ at: requestedAt, ua: navigator.userAgent }),
    }).then(function (response) {
      return response.json().catch(function () { return {} }).then(function (payload) {
        if (!response.ok || payload.ok !== true) {
          var refused = new Error((payload && payload.error) || ('HTTP ' + response.status))
          refused.reason = (payload && payload.reason) || 'refused'
          throw refused
        }
        // 外壳通常几百毫秒后消失；它还在就把用户从遮罩里放出来
        setTimeout(function () {
          hideOverlay()
          busy = false
          renderButton()
          toast('已下发重启指令，但窗口还在。\n请手动退出并重新打开 DSH，或稍后再点一次。', 10000)
        }, 20000)
      })
    }).catch(function (error) {
      busy = false
      lsDel(PENDING_KEY)
      // 无论什么原因被拒，遮罩都必须撤掉 —— 否则弹窗关掉了，那个「正在热重启」的画面还赖着
      hideOverlay()
      renderButton()
      var reason = (error && error.reason) || 'refused'
      var text = String((error && error.message) || error)
      if (reason === 'cooldown') {
        // 冷却期只是让你等几秒，不是故障：不自动跑自检，也不摆出排查的架势
        dialog('稍等一下再试', [
          text,
          '',
          '这不是出错 —— 上一次重启刚发生过，等几秒再点一次就好。',
        ], [{ label: '好', primary: true, onClick: function () {} }])
        return
      }
      // 真的被拒才是需要答案的时候：自动跑一次自检，把报告准备好
      autoDiagnose('restart-refused')
      dialog('无法发起热重启', [
        '宿主拒绝了这次重启请求：',
        text,
        '',
        '已自动开始自检，自检大概十几秒，进度会显示在页面上，完成后直接给你报告路径。',
      ], [
        { label: '立即自检', onClick: function () { runSelfCheck('user-request-after-refusal') } },
        { label: '好', primary: true, onClick: function () {} },
      ])
    })
  }

  function showRestartedToast() {
    var pending = jsonGet(PENDING_KEY)
    if (!pending || typeof pending.at !== 'number') return
    lsDel(PENDING_KEY)
    var ageMs = Date.now() - pending.at
    if (ageMs > 10 * 60 * 1000 || ageMs < 1500) return
    toast('DSH 已热重启完成（约 ' + Math.round(ageMs / 1000) + ' 秒）', 8000)
    // 这里曾经用 window.focus() 循环把窗口叫到前台，已删除：
    // 实测（window-watch2.log 三次重启）新窗口本来就是可见 + 前台，
    // 那个 4 秒循环只会在用户切到别的窗口时反复抢回焦点，纯属添乱。
  }

  function refreshStatus() {
    return fetch(API + '/status.json', { credentials: 'same-origin', headers: { accept: 'application/json' } })
      .then(function (response) {
        if (!response.ok) throw new Error('HTTP ' + response.status)
        return response.json()
      })
      .then(function (payload) {
        canRestart = !!(payload && payload.canRestart)
        reason = String((payload && payload.reason) || '')
        detect = (payload && payload.detect) || null
        runningVersion = String((payload && payload.runningVersion) || VERSION)
        restartRequired = !!(payload && payload.restartRequired)
        noteDiagnoseReport(payload && payload.lastDiagnoseReport)
      })
      .catch(function () {
        canRestart = null
        reason = '宿主路由不可达'
        detect = null
        runningVersion = ''
        restartRequired = false
      })
      .then(function () { renderButton() })
  }

  // 报告生成后，把**完整路径**明确显示出来 —— 用户只要照着找那个文件就行。
  // 两个闸门缺一不可：
  //   ① 只提示用户自己触发的那种（manual = 手工双击跑的，不该弹）
  //   ② 同一份报告**一辈子只提示一次**（记在 localStorage，刷新/重启都不会再弹）
  function noteDiagnoseReport(report) {
    if (!report || !report.path) return
    if (report.trigger === 'manual' || !report.trigger) return
    if (report.path === reportShown) return
    if (lsGet(SHOWN_KEY) === report.path) return
    // 只提示最近半小时内的报告，避免翻旧账
    if (!report.at || (Date.now() - report.at) > 30 * 60 * 1000) return
    reportShown = report.path
    lsSet(SHOWN_KEY, report.path)
    toast('诊断报告已生成，位置：\n' + report.path + '\n\n把这个文件发给作者即可。', 15000)
  }

  function onKeydown(event) {
    if (event.key === 'Escape' && dom.mask) {
      closeModal()
      event.stopPropagation()
    }
  }

  // —— 启动覆盖层 -------------------------------------------------------------
  // 为什么需要：DSH 从进程起来到页面真正画出来约 10 秒（实测 launch → 页面就绪 12 秒，
  // 其中宿主挂载就占 9~10 秒，是 DSH 自己的启动时间，插件动不了）。这段时间窗口里是
  // 空白的，用户看到的就是"白窗口"或者干脆以为没起来。
  // 我们的脚本在 DOMContentLoaded 就跑了 —— 比应用自己的画面早得多 —— 所以先铺一层
  // 我们自己的"正在启动"，等应用真的画出来再淡出。
  // 就绪信号用两个：① 窗口标题不再是占位标题（实测页面就绪那一刻标题会变）；
  // ② 应用根节点里出现了有内容的可见元素。任一命中，或者 45 秒兜底，就撤掉。
  var STARTUP_PLACEHOLDER_TITLES = ['', 'DeepSeek Harness']
  function appLooksReady() {
    try {
      var title = String(document.title || '')
      if (STARTUP_PLACEHOLDER_TITLES.indexOf(title) === -1 && title.length > 0) return true
      var roots = document.querySelectorAll('#root, #app, [class*="dsh-"]')
      for (var i = 0; i < roots.length; i++) {
        var node = roots[i]
        if (node === dom.startup) continue
        if (node.offsetParent !== null && node.textContent && node.textContent.trim().length > 40) return true
      }
    } catch (error) { /* 判不出来就一直等到兜底 */ }
    return false
  }

  function showStartupCard() {
    if (dom.startup) return
    var card = el('div', null)
    card.id = 'dsh-hr-startup'
    card.style.cssText = [
      'position:fixed', 'left:50%', 'top:50%', 'transform:translate(-50%,-50%)',
      'z-index:2147483000', 'pointer-events:none',
      'background:#1f2430', 'color:#e8ecf3', 'border:1px solid #333c4d',
      'border-radius:12px', 'padding:18px 22px', 'min-width:260px',
      'box-shadow:0 12px 40px rgba(0,0,0,.45)', 'font-size:13px', 'line-height:1.7',
      'font-family:inherit', 'text-align:center', 'transition:opacity .35s ease',
    ].join(';')
    var title = el('div', null, 'DSH 正在启动…')
    title.style.cssText = 'font-size:14px;font-weight:600;margin-bottom:6px'
    var spin = el('div', null)
    spin.style.cssText = [
      'height:4px', 'border-radius:2px', 'margin:10px 0 8px',
      'background:linear-gradient(90deg,#2f6df6 0%,#2f6df6 40%,#2a3242 40%,#2a3242 100%)',
      'background-size:250% 100%', 'animation:dsh-hr-startup 1.1s linear infinite',
    ].join(';')
    var hint = el('div', null, '大概需要 10 秒左右，不用点托盘')
    hint.style.cssText = 'opacity:.72;font-size:12px'
    var keyframes = el('style')
    keyframes.textContent = '@keyframes dsh-hr-startup{0%{background-position:0 0}100%{background-position:-250% 0}}'
    card.appendChild(keyframes)
    card.appendChild(title)
    card.appendChild(spin)
    card.appendChild(hint)
    ;(document.body || document.documentElement).appendChild(card)
    dom.startup = card
  }

  function hideStartupCard() {
    var card = dom.startup
    if (!card) return
    dom.startup = null
    card.style.opacity = '0'
    setTimeout(function () {
      try { if (card.parentNode) card.parentNode.removeChild(card) } catch (error) { /* 忽略 */ }
    }, 400)
  }

  // 挂上之后盯着就绪信号；最多等 45 秒，绝不粘住页面。
  function watchStartupCard() {
    if (appLooksReady()) return
    showStartupCard()
    var started = Date.now()
    var timer = setInterval(function () {
      var tooLong = Date.now() - started > 45000
      if (appLooksReady() || tooLong) {
        clearInterval(timer)
        hideStartupCard()
      }
    }, 300)
  }

  // —— 立刻压深底色（脚本执行的第一刻，早于任何布局） ---------------------------
  // 为什么：窗口一建好我们就把它显示出来（show-window.ps1），而页面这时还没画 ——
  // Electron 露出的是默认白底，用户看到"一个白色页面跳出来"。
  // 我们是页面里执行最早的脚本，所以在 <html> 上先压一层和 DSH 同色的深底，
  // 那一下就从"刺眼的白"变成"安静的深色"。
  try {
    var htmlRoot = document.documentElement
    if (htmlRoot) {
      htmlRoot.style.background = '#12151c'
      htmlRoot.style.colorScheme = 'dark'
    }
  } catch (error) { /* 压不上只是观感差一点，不影响功能 */ }

  // 卡片也在这里就挂上：脚本一执行（早于 DOMContentLoaded、远早于应用画出界面）
  // 就已经铺好，所以窗口一被显示出来，里面就是这句话而不是白板。
  // showStartupCard 会退到 documentElement 上，body 还不存在也没关系。
  watchStartupCard()

  function boot() {
    try {
      if (!document.body) return
      var style = el('style')
      style.textContent = CSS
      ;(document.head || document.documentElement).appendChild(style)
      buildButton()
      showRestartedToast()
      refreshStatus()
      document.addEventListener('keydown', onKeydown, true)
    } catch (error) {
      try { console.error('[dsh-hot-restart] ui boot failed:', error) } catch (e) { /* 忽略 */ }
    }
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot, { once: true })
  else boot()
})()

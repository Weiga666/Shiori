(() => {
  'use strict';

  const ROAD_CLASSES = [
    ['freeway', '國道 (freeway)'],
    ['expressway', '快速道路 (expressway)'],
    ['major_road', '主要幹道 (major_road)'],
    ['arterial', '次要幹道 (arterial)'],
    ['collector', '集散道路 (collector)'],
    ['minor_road', '一般道路 (minor_road)'],
    ['local', '社區道路 (local)'],
    ['lane', '巷道 (lane)'],
    ['alley', '弄道 (alley)'],
    ['track', '產業／農路 (track)'],
  ];

  const ROAD_FORMS = [
    ['normal', '一般平面 (normal)'],
    ['divided_road', '分隔島道路 (divided_road)'],
    ['fast_lane', '快車道 (fast_lane)'],
    ['slow_lane', '慢車道 (slow_lane)'],
    ['freeway_viaduct', '國道高架 (freeway_viaduct)'],
    ['expressway_viaduct', '快速高架 (expressway_viaduct)'],
    ['arterial_viaduct', '市區高架 (arterial_viaduct)'],
    ['under_viaduct', '橋下平面 (under_viaduct)'],
    ['bridge', '橋樑 (bridge)'],
    ['overpass', '陸橋 (overpass)'],
    ['tunnel', '隧道 (tunnel)'],
    ['underpass', '車行地下道 (underpass)'],
    ['underpass_surface', '地下道側平面 (underpass_surface)'],
    ['freeway_ramp', '國道匝道 (freeway_ramp)'],
    ['interchange_ramp', '交流道／匝道 (interchange_ramp)'],
    ['roundabout', '圓環 (roundabout)'],
    ['frontage_road', '側車道 (frontage_road)'],
    ['service_area', '服務區 (service_area)'],
    ['junction_connector', '路口連接段 (junction_connector)'],
    ['lane_connector', '車道切換段 (lane_connector)'],
    ['turn_bay', '轉向車道 (turn_bay)'],
    ['restricted_lane', '管制車道 (restricted_lane)'],
    ['mountain_road', '山路 (mountain_road)'],
  ];

  const CAMERA_TYPES = [
    ['fixed_speed', '固定測速 (fixed_speed)'],
    ['red_light_speed', '闖紅燈兼測速 (red_light_speed)'],
    ['red_light', '闖紅燈照相 (red_light)'],
    ['ai_enforcement', '科技執法 (ai_enforcement)'],
    ['mobile_speed', '移動測速 (mobile_speed)'],
    ['section_start', '區間測速起點 (section_start)'],
    ['section_end', '區間測速終點 (section_end)'],
  ];

  const REPORT_CATEGORY_META = {
    camera_exists: { label: '測速確認存在', cls: 'tag-green' },
    camera_gone: { label: '測速已拆除／不存在', cls: 'tag-red' },
    camera_missing: { label: '遺漏測速／科技執法', cls: 'tag-amber' },
    camera_wrong_limit: { label: '測速速限有誤', cls: 'tag-amber' },
    parking_error: { label: '停車場標籤錯誤', cls: 'tag-blue' },
    tag_error: { label: '地圖標籤錯誤', cls: 'tag-purple' },
    lane_error: { label: '車道預告錯誤', cls: 'tag-purple' },
    turn_restriction_error: { label: '禁轉／待轉錯誤', cls: 'tag-red' },
    road_error: { label: '道路／單行錯誤', cls: 'tag-blue' },
    other: { label: '其他回報', cls: '' },
  };

  const REPORT_CAM_TYPE_MAP = {
    fixed: 'fixed_speed',
    fixed_speed: 'fixed_speed',
    mobile: 'mobile_speed',
    mobile_speed: 'mobile_speed',
    tech: 'ai_enforcement',
    ai_enforcement: 'ai_enforcement',
    red_light: 'red_light',
    red_light_speed: 'red_light_speed',
    section_start: 'section_start',
    section_end: 'section_end',
    unknown: 'fixed_speed',
  };

  const DIFF_CATEGORIES = [
    { key: 'missing_major_or_ramp', label: '重要路/匝道缺漏', short: '重要路/匝道', color: '#ef4444', icon: '🔴', defaultOn: true },
    { key: 'missing_turnbay_or_median', label: '槽化右轉/分隔島缺口', short: '槽化/分隔島', color: '#f97316', icon: '🟠', defaultOn: true },
    { key: 'oneway_direction_conflict', label: '單雙向/方向衝突', short: '單雙向衝突', color: '#eab308', icon: '🟡', defaultOn: true },
    { key: 'vehicle_access_mismatch', label: '汽/重機/白牌權限差異', short: '車種權限', color: '#a855f7', icon: '🟣', defaultOn: true },
    { key: 'structure_or_speed_mismatch', label: '高架/隧道/速限差異', short: '高架/速限', color: '#3b82f6', icon: '🔵', defaultOn: true },
    { key: 'missing_minor_named_road', label: '一般具名道路缺漏', short: '具名道路缺漏', color: '#ec4899', icon: '🩷', defaultOn: true },
    { key: 'new_major_in_osm', label: 'OSM 新闢重要路', short: 'OSM新闢路', color: '#22c55e', icon: '🟢', defaultOn: false },
  ];
  const DIFF_CAT_MAP = Object.fromEntries(DIFF_CATEGORIES.map((c) => [c.key, c]));
  const DIFF_COLOR_MATCH_EXPR = [
    'match', ['get', 'category'],
    'missing_major_or_ramp', '#ef4444',
    'missing_turnbay_or_median', '#f97316',
    'oneway_direction_conflict', '#eab308',
    'vehicle_access_mismatch', '#a855f7',
    'structure_or_speed_mismatch', '#3b82f6',
    'missing_minor_named_road', '#ec4899',
    'new_major_in_osm', '#22c55e',
    '#f59e0b',
  ];

  const BASEMAPS = {
    esri_dark: {
      tiles: ['https://services.arcgisonline.com/arcgis/rest/services/Canvas/World_Dark_Gray_Base/MapServer/tile/{z}/{y}/{x}'],
      attribution: '© Esri Dark Gray Canvas',
      maxzoom: 16,
    },
    nlsc_photomix: {
      tiles: ['https://wmts.nlsc.gov.tw/wmts/PHOTO_MIX/default/GoogleMapsCompatible/{z}/{y}/{x}'],
      attribution: '內政部國土測繪中心 正射影像＋路名混合',
      maxzoom: 19,
    },
    nlsc_photo: {
      tiles: ['https://wmts.nlsc.gov.tw/wmts/PHOTO2/default/GoogleMapsCompatible/{z}/{y}/{x}'],
      attribution: '內政部國土測繪中心 正射影像',
      maxzoom: 19,
    },
    nlsc_emap: {
      tiles: ['https://wmts.nlsc.gov.tw/wmts/EMAP/default/GoogleMapsCompatible/{z}/{y}/{x}'],
      attribution: '內政部國土測繪中心 臺灣通用電子地圖',
      maxzoom: 19,
    },
    esri_sat: {
      tiles: ['https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'],
      attribution: '© Esri World Imagery',
      maxzoom: 19,
    },
    blank_dark: {
      tiles: [],
      attribution: '離線純黑底圖',
      maxzoom: 19,
    },
  };

  const TOOL_HINTS = {
    select: '選取模式 (1)：點擊道路、複合路口、紅綠燈或測速圖示檢視與編輯屬性；W/A/S/D 平移地圖（Shift 加速）；點擊禁轉弧線可快速刪除。',
    camera: '測速／科技執法工具 (2)：點擊地圖空處放置新測速點，或點擊既有測速圖示編輯／移動／刪除。',
    edit_geom: '拉線／幾何模式 (3)：先點選路段，拖曳頂點改線型、點藍點加點、右鍵或點選後按「刪除選中頂點」，最後按「儲存幾何」。',
    draw_road: '畫新路模式 (4)：在地圖連續點擊畫出新道路或匝道（端點 12m 內自動吸附節點或切開既有道路接通）。',
    split: '分割模式 (5)：點擊道路任意位置，立即拆分為兩條相連路段並自動遷移禁轉／待轉。',
    flip_oneway: '單行道快切模式 (6)：直接點擊任意道路，循環切換「正向單行 → 反向單行 → 雙向 → 封閉」。',
    turn_restriction: '禁轉工具 (7)：兩點智慧補齊！先點「起點路段」再點「目標路段」，自動補齊複合路口內部短段（亦可切手動逐段加選）。',
    two_stage: '待轉工具 (8)：點擊道路檢視並一鍵開關該路段正向／反向的白牌機車兩段式左轉。',
    merge_nodes: '合併路口模式 (9)：點擊鄰近路口節點（或直接點擊短連接段一次選取兩端點），合併多餘節點並自動遷移禁轉。',
    junction_group: '複合路口工具 (J)：點選多個節點或直接點擊 1 條內部短段（自動選取兩端點），一鍵建立複合路口並合一紅綠燈顯示。',
    route_test: '三車種即時尋路測試 (0)：點擊起點 A 與終點 B（可拖曳圖釘微調），即時對比汽車／重機／白牌路線！',
  };

  const state = {
    tool: 'select',
    colorMode: 'road_class',
    basemap: 'esri_dark',
    selectedLinkId: null,
    selectedLinkDetail: null,
    selectedEndMarkerA: null,
    selectedEndMarkerB: null,
    selectedCameraId: null,
    selectedCameraDetail: null,
    selectedJunctionId: null,
    selectedJunctionDetail: null,
    jgRelocateMode: false,
    jgDraftNodeIds: [],
    laneEditor: { activeDir: 'fwd', fwd: [], bwd: [] },
    viewportData: null,
    nodesIndex: [],
    // Geometry edit state
    editCoords: [],
    editSnapStart: null,
    editSnapEnd: null,
    editSnapEnabled: true,
    editMoveMode: 'move_node',
    editDirty: false,
    isDraggingVertex: false,
    lastVertexDragEndTs: 0,
    altPressed: false,
    selectedVertexIdx: null,
    vertexMarkers: [],
    // New camera draft state
    newCamDraft: null,
    newCamMarker: null,
    moveCamMarker: null,
    // Draw road state
    drawCoords: [],
    // Turn restriction chain & smart 2-click state
    trSmartMode: true,
    trFromLink: null,
    trToLink: null,
    trSignedPath: [],
    trResolveInfo: null,
    trCandidates: [],
    trSelectedCandIdx: null,
    trResolving: false,
    trChainIds: [],
    trChainFeatures: [],
    // Merge nodes state
    mergeNodeIds: [],
    // Route test state
    routeA: null,
    routeB: null,
    routePinA: null,
    routePinB: null,
    routeResult: null,
    routeLoading: false,
    routeVisible: { car: true, bigbike: true, scooter: true },
    routeDay: 'mon',
    routeTime: '12:00',
    // Reports inbox state
    reportStatusFilter: 'pending',
    reportsData: null,
    reportMarker: null,
    // Legacy ghost & diff hotspot state
    diffAvailable: false,
    diffSummary: null,
    diffCategories: new Set(DIFF_CATEGORIES.filter((c) => c.defaultOn).map((c) => c.key)),
    diffStatusFilter: 'pending',
    diffInBbox: false,
    diffQuery: '',
    diffOffset: 0,
    diffLimit: 80,
    diffTotal: 0,
    diffItems: [],
    selectedDiffId: null,
    selectedDiffDetail: null,
    diffFetchTimer: null,
    diffAbortCtrl: null,
    diffFlashTimer: null,
    diffSearchTimer: null,
    poiMarker: null,
    gpsMarker: null,
    // Build & R2 Publish state
    buildPollTimer: null,
    pubPollTimer: null,
    lastDryRun: null,
    fetchTimer: null,
    indexReady: false,
    authRequired: false,
    sheetState: 'collapsed',
  };

  // ---------------------------------------------------------------------------
  // Formatting & Smart Time-Window Parser Helpers
  // ---------------------------------------------------------------------------
  const DAY_ZH_MAP = {
    mon: '週一', tue: '週二', wed: '週三', thu: '週四', fri: '週五', sat: '週六', sun: '週日',
  };

  function formatDaysZh(days) {
    const clean = String(days || 'all').trim().toLowerCase();
    if (!clean || clean === 'all') return '每天（週一～週日）';
    const parts = clean.split(',').map((s) => s.trim()).filter(Boolean);
    const key = parts.join(',');
    if (key === 'mon,tue,wed,thu,fri') return '平日（週一～週五）';
    if (key === 'sat,sun') return '假日（週六日）';
    if (parts.length === 7 && Object.keys(DAY_ZH_MAP).every((d) => parts.includes(d))) {
      return '每天（週一～週日）';
    }
    return parts.map((p) => DAY_ZH_MAP[p] || p).join('、');
  }

  function onewayLabelZh(ow) {
    if (ow === 'forward') return '正向單行';
    if (ow === 'backward') return '反向單行';
    if (ow === 'closed') return '封閉禁行';
    return '雙向';
  }

  function roadDisplayName(name, routeRef, linkId) {
    const n = String(name || '').trim();
    const r = String(routeRef || '').trim();
    if (n && r && !n.includes(r)) return `${n} (${r})`;
    return n || r || `(無路名路段 #${linkId})`;
  }

  function parseSingleTimeToken(tok) {
    const s = String(tok || '').trim();
    if (!s) return null;
    let h = -1;
    let m = -1;
    let mColon = s.match(/^(\d{1,2}):(\d{2})$/);
    if (mColon) {
      h = Number(mColon[1]);
      m = Number(mColon[2]);
    } else if (/^\d{4}$/.test(s)) {
      h = Number(s.slice(0, 2));
      m = Number(s.slice(2, 4));
    } else if (/^\d{3}$/.test(s)) {
      h = Number(s.slice(0, 1));
      m = Number(s.slice(1, 3));
    } else if (/^\d{1,2}$/.test(s)) {
      h = Number(s);
      m = 0;
    } else {
      return null;
    }
    if (!Number.isInteger(h) || !Number.isInteger(m)) return null;
    if (h < 0 || h > 24 || m < 0 || m > 59) return null;
    if (h === 24 && m !== 0) return null;
    return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`;
  }

  function parseTimeWindowsInput(raw) {
    const trimmed = String(raw == null ? '' : raw).trim();
    if (!trimmed) {
      return { ok: true, isAllDay: true, windows: [], summary: '全天（24 小時生效）' };
    }
    // Normalize full-width digits and punctuation
    let norm = trimmed
      .replace(/[０-９]/g, (ch) => String.fromCharCode(ch.charCodeAt(0) - 0xFEE0))
      .replace(/：/g, ':')
      .replace(/[～〜—–－]/g, '-')
      .replace(/[，、；;]/g, ',')
      .replace(/　/g, ' ')
      .replace(/\s*([-~])\s*/g, '$1');

    const windows = [];
    const groups = norm.split(',').map((g) => g.trim()).filter(Boolean);
    if (!groups.length) {
      return { ok: true, isAllDay: true, windows: [], summary: '全天（24 小時生效）' };
    }

    for (const grp of groups) {
      const tokens = grp.split(/\s+/).filter(Boolean);
      const pending = [];

      const pushPair = (rawA, rawB, srcLabel) => {
        const t1 = parseSingleTimeToken(rawA);
        const t2 = parseSingleTimeToken(rawB);
        if (!t1 || !t2) {
          return `無法解析「${srcLabel}」（小時需 0–24、分鐘需 00–59）`;
        }
        if (t1 === t2) {
          return `起始與結束時間不可相同（${t1}）`;
        }
        windows.push({ date_from: '01-01', date_to: '12-31', time_from: t1, time_to: t2 });
        return null;
      };

      for (const tok of tokens) {
        if (tok.includes('-') || tok.includes('~')) {
          if (pending.length) {
            return { ok: false, error: `時段「${pending[0]}」缺少結束時間` };
          }
          const parts = tok.split(/[-~]/);
          if (parts.length !== 2 || !parts[0] || !parts[1]) {
            return { ok: false, error: `無法解析「${tok}」，請輸入如 0700-0900 或 7-9` };
          }
          const err = pushPair(parts[0], parts[1], tok);
          if (err) return { ok: false, error: err };
        } else if (/^\d{8}$/.test(tok)) {
          if (pending.length) {
            return { ok: false, error: `時段「${pending[0]}」缺少結束時間` };
          }
          const err = pushPair(tok.slice(0, 4), tok.slice(4, 8), tok);
          if (err) return { ok: false, error: err };
        } else if (/^\d{7}$/.test(tok)) {
          if (pending.length) {
            return { ok: false, error: `時段「${pending[0]}」缺少結束時間` };
          }
          const err = pushPair(tok.slice(0, 3), tok.slice(3, 7), tok);
          if (err) return { ok: false, error: err };
        } else {
          pending.push(tok);
          if (pending.length === 2) {
            const err = pushPair(pending[0], pending[1], `${pending[0]} ${pending[1]}`);
            if (err) return { ok: false, error: err };
            pending.length = 0;
          }
        }
      }
      if (pending.length) {
        return { ok: false, error: `「${pending[0]}」不是完整的起訖時段（範例：07000900、7-9、07:00-09:00）` };
      }
    }

    if (!windows.length) {
      return { ok: false, error: '無法解析任何有效時段' };
    }
    return {
      ok: true,
      isAllDay: false,
      windows,
      summary: windows.map((w) => `${w.time_from}–${w.time_to}`).join('、'),
    };
  }

  window.__SHIORI_EDITOR_HELPERS = { parseTimeWindowsInput, formatDaysZh };

  const $ = (id) => document.getElementById(id);
  const esc = (s) =>
    String(s == null ? '' : s)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');

  const isMobileLayout = () => window.matchMedia('(max-width: 860px)').matches;

  let toastTimer = null;
  function showToast(msg, isError = false) {
    const el = $('toast');
    el.textContent = msg;
    el.className = isError ? 'toast error' : 'toast';
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.add('hidden'), isError ? 4200 : 2600);
  }

  async function apiGet(url) {
    const r = await fetch(url);
    if (r.status === 401) {
      window.location.replace('/login');
      throw new Error('請先登入');
    }
    const j = await r.json();
    if (!r.ok && !j.error) throw new Error(`HTTP ${r.status}`);
    return j;
  }

  async function apiPost(url, body) {
    const r = await fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body || {}),
    });
    if (r.status === 401) {
      window.location.replace('/login');
      throw new Error('請先登入');
    }
    const j = await r.json();
    if (!r.ok && j.ok !== false && !j.error) throw new Error(`HTTP ${r.status}`);
    return j;
  }

  // ---------------------------------------------------------------------------
  // Mobile 3-Stage Bottom Sheet Controller (< 860px)
  // ---------------------------------------------------------------------------
  const SHEET_ORDER = ['collapsed', 'half', 'full'];
  const SHEET_LABELS = { collapsed: '展開', half: '全開', full: '收合' };

  function setSheetState(nextState, summaryText) {
    if (!SHEET_ORDER.includes(nextState)) nextState = 'collapsed';
    state.sheetState = nextState;
    const sheet = $('sidebarSheet');
    sheet.dataset.sheetState = nextState;
    if (summaryText !== undefined) {
      $('sheetSummaryText').textContent = summaryText;
    }
    $('sheetStateLabel').textContent = SHEET_LABELS[nextState] || '展開';
  }

  function initMobileSheetGestures() {
    const handle = $('sheetHandleBar');
    let startY = 0;
    let moved = false;

    handle.addEventListener('touchstart', (e) => {
      if (!isMobileLayout() || !e.touches.length) return;
      startY = e.touches[0].clientY;
      moved = false;
    }, { passive: true });

    handle.addEventListener('touchmove', (e) => {
      if (!isMobileLayout() || !e.touches.length) return;
      if (Math.abs(e.touches[0].clientY - startY) > 14) moved = true;
    }, { passive: true });

    handle.addEventListener('touchend', (e) => {
      if (!isMobileLayout()) return;
      const endY = e.changedTouches && e.changedTouches.length ? e.changedTouches[0].clientY : startY;
      const dy = endY - startY;
      const curIdx = SHEET_ORDER.indexOf(state.sheetState);
      if (dy < -36) {
        setSheetState(SHEET_ORDER[Math.min(SHEET_ORDER.length - 1, curIdx + 1)]);
      } else if (dy > 36) {
        setSheetState(SHEET_ORDER[Math.max(0, curIdx - 1)]);
      } else if (!moved) {
        setSheetState(SHEET_ORDER[(curIdx + 1) % SHEET_ORDER.length]);
      }
    });

    handle.addEventListener('click', () => {
      if (!isMobileLayout()) return;
      const curIdx = SHEET_ORDER.indexOf(state.sheetState);
      setSheetState(SHEET_ORDER[(curIdx + 1) % SHEET_ORDER.length]);
    });
  }

  // ---------------------------------------------------------------------------
  // Canvas Icons (Zero External Sprite Dependencies)
  // ---------------------------------------------------------------------------
  function makeBadgeIcon(bgColor, borderColor, glyph, textColor = '#ffffff') {
    const c = document.createElement('canvas');
    c.width = 40; c.height = 40;
    const ctx = c.getContext('2d');
    ctx.beginPath();
    ctx.arc(20, 20, 16, 0, Math.PI * 2);
    ctx.fillStyle = bgColor;
    ctx.fill();
    ctx.lineWidth = 3;
    ctx.strokeStyle = borderColor;
    ctx.stroke();
    ctx.fillStyle = textColor;
    ctx.font = 'bold 15px sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(glyph, 20, 21);
    return ctx.getImageData(0, 0, 40, 40);
  }

  function registerCanvasIcons(map) {
    // 1. Directional Oneway Arrow
    {
      const c = document.createElement('canvas');
      c.width = 28; c.height = 20;
      const ctx = c.getContext('2d');
      ctx.fillStyle = '#0f172a';
      ctx.beginPath();
      ctx.moveTo(2, 5); ctx.lineTo(15, 5); ctx.lineTo(15, 1); ctx.lineTo(27, 10);
      ctx.lineTo(15, 19); ctx.lineTo(15, 15); ctx.lineTo(2, 15); ctx.closePath();
      ctx.fill();
      ctx.fillStyle = '#fef08a';
      ctx.beginPath();
      ctx.moveTo(4, 7); ctx.lineTo(16, 7); ctx.lineTo(16, 3.5); ctx.lineTo(24.5, 10);
      ctx.lineTo(16, 16.5); ctx.lineTo(16, 13); ctx.lineTo(4, 13); ctx.closePath();
      ctx.fill();
      map.addImage('oneway-arrow', ctx.getImageData(0, 0, 28, 20), { pixelRatio: 2 });
    }
    // 2. Red & Orange Turn Restriction Arrowheads
    for (const [imgName, fillCol] of [['tr-arrow', '#ef4444'], ['tr-arrow-timed', '#f97316']]) {
      const c = document.createElement('canvas');
      c.width = 24; c.height = 24;
      const ctx = c.getContext('2d');
      ctx.fillStyle = fillCol;
      ctx.strokeStyle = '#ffffff';
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.moveTo(4, 4); ctx.lineTo(21, 12); ctx.lineTo(4, 20); ctx.lineTo(8, 12); ctx.closePath();
      ctx.fill(); ctx.stroke();
      map.addImage(imgName, ctx.getImageData(0, 0, 24, 24), { pixelRatio: 2 });
    }
    // 2b. Bright Cyan Selected Road Direction Arrow (A -> B)
    {
      const c = document.createElement('canvas');
      c.width = 34; c.height = 24;
      const ctx = c.getContext('2d');
      ctx.fillStyle = '#020617';
      ctx.beginPath();
      ctx.moveTo(2, 6); ctx.lineTo(17, 6); ctx.lineTo(17, 1); ctx.lineTo(32, 12);
      ctx.lineTo(17, 23); ctx.lineTo(17, 18); ctx.lineTo(2, 18); ctx.closePath();
      ctx.fill();
      ctx.fillStyle = '#22d3ee';
      ctx.beginPath();
      ctx.moveTo(4.5, 8.5); ctx.lineTo(18.5, 8.5); ctx.lineTo(18.5, 4.5); ctx.lineTo(28.5, 12);
      ctx.lineTo(18.5, 19.5); ctx.lineTo(18.5, 15.5); ctx.lineTo(4.5, 15.5); ctx.closePath();
      ctx.fill();
      map.addImage('selected-dir-arrow', ctx.getImageData(0, 0, 34, 24), { pixelRatio: 2 });
    }
    // 2c. Vertical 3-Color Traffic Signal Icon
    {
      const c = document.createElement('canvas');
      c.width = 28; c.height = 50;
      const ctx = c.getContext('2d');
      ctx.fillStyle = '#0f172a';
      ctx.strokeStyle = '#e2e8f0';
      ctx.lineWidth = 2.5;
      ctx.beginPath();
      ctx.roundRect(4, 3, 20, 44, 7);
      ctx.fill();
      ctx.stroke();
      const lights = [
        [14, 12, '#ef4444'],
        [14, 25, '#f59e0b'],
        [14, 38, '#22c55e'],
      ];
      for (const [lx, ly, col] of lights) {
        ctx.beginPath();
        ctx.arc(lx, ly, 4.6, 0, Math.PI * 2);
        ctx.fillStyle = col;
        ctx.fill();
      }
      map.addImage('signal-icon', ctx.getImageData(0, 0, 28, 50), { pixelRatio: 2 });
    }
    // 2d. Unified Junction Group Traffic Signal Icon (with crisp cyan halo border)
    {
      const c = document.createElement('canvas');
      c.width = 36; c.height = 58;
      const ctx = c.getContext('2d');
      ctx.fillStyle = 'rgba(56, 189, 248, 0.28)';
      ctx.beginPath();
      ctx.roundRect(2, 2, 32, 54, 10);
      ctx.fill();
      ctx.fillStyle = '#0b1120';
      ctx.strokeStyle = '#38bdf8';
      ctx.lineWidth = 3;
      ctx.beginPath();
      ctx.roundRect(6, 5, 24, 48, 8);
      ctx.fill();
      ctx.stroke();
      const lights = [
        [18, 15, '#ef4444'],
        [18, 29, '#f59e0b'],
        [18, 43, '#22c55e'],
      ];
      for (const [lx, ly, col] of lights) {
        ctx.beginPath();
        ctx.arc(lx, ly, 5.2, 0, Math.PI * 2);
        ctx.fillStyle = col;
        ctx.fill();
      }
      map.addImage('jg-signal-icon', ctx.getImageData(0, 0, 36, 58), { pixelRatio: 2 });
    }
    // 2e. Non-signalized Junction Group Center Diamond Badge
    {
      const c = document.createElement('canvas');
      c.width = 32; c.height = 32;
      const ctx = c.getContext('2d');
      ctx.beginPath();
      ctx.moveTo(16, 3); ctx.lineTo(29, 16); ctx.lineTo(16, 29); ctx.lineTo(3, 16); ctx.closePath();
      ctx.fillStyle = 'rgba(15, 23, 42, 0.92)';
      ctx.fill();
      ctx.lineWidth = 3;
      ctx.strokeStyle = '#a855f7';
      ctx.stroke();
      ctx.beginPath();
      ctx.arc(16, 16, 4, 0, Math.PI * 2);
      ctx.fillStyle = '#c084fc';
      ctx.fill();
      map.addImage('jg-center-badge', ctx.getImageData(0, 0, 32, 32), { pixelRatio: 2 });
    }
    // 3. Blue Scooter 2-Stage Turn Badge
    {
      const c = document.createElement('canvas');
      c.width = 36; c.height = 36;
      const ctx = c.getContext('2d');
      ctx.fillStyle = '#0284c7';
      ctx.strokeStyle = '#ffffff';
      ctx.lineWidth = 3;
      ctx.beginPath();
      ctx.roundRect(4, 4, 28, 28, 6);
      ctx.fill(); ctx.stroke();
      ctx.fillStyle = '#ffffff';
      ctx.font = 'bold 18px sans-serif';
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText('2', 18, 19);
      map.addImage('hook-badge', ctx.getImageData(0, 0, 36, 36), { pixelRatio: 2 });
    }
    // 4. Enforcement Camera Badges
    map.addImage('cam-fixed', makeBadgeIcon('#dc2626', '#ffffff', '速'), { pixelRatio: 2 });
    map.addImage('cam-ai', makeBadgeIcon('#7e22ce', '#f3e8ff', 'AI'), { pixelRatio: 2 });
    map.addImage('cam-mobile', makeBadgeIcon('#d97706', '#fef3c7', '移'), { pixelRatio: 2 });
    map.addImage('cam-section', makeBadgeIcon('#0891b2', '#cffafe', '區'), { pixelRatio: 2 });
    map.addImage('cam-redlight', makeBadgeIcon('#be123c', '#ffe4e6', '紅'), { pixelRatio: 2 });
  }

  // ---------------------------------------------------------------------------
  // Color Expressions & Legends
  // ---------------------------------------------------------------------------
  function getRoadColorExpr(mode) {
    if (mode === 'scooter') {
      return [
        'case',
        ['==', ['get', 'oneway'], 'closed'], '#475569',
        ['==', ['get', 'allow_scooter'], 0], '#ef4444',
        ['==', ['get', 'road_form'], 'slow_lane'], '#22d3ee',
        '#10b981',
      ];
    }
    if (mode === 'bigbike') {
      return [
        'case',
        ['==', ['get', 'oneway'], 'closed'], '#475569',
        ['==', ['get', 'allow_bigbike'], 0], '#ef4444',
        '#38bdf8',
      ];
    }
    if (mode === 'speed') {
      return [
        'case',
        ['==', ['get', 'oneway'], 'closed'], '#475569',
        ['>=', ['get', 'speed_fwd_kmh'], 90], '#ef4444',
        ['>=', ['get', 'speed_fwd_kmh'], 70], '#f97316',
        ['>=', ['get', 'speed_fwd_kmh'], 60], '#eab308',
        ['>=', ['get', 'speed_fwd_kmh'], 50], '#22c55e',
        ['>=', ['get', 'speed_fwd_kmh'], 40], '#38bdf8',
        '#a855f7',
      ];
    }
    if (mode === 'structure') {
      return [
        'case',
        ['==', ['get', 'oneway'], 'closed'], '#475569',
        ['==', ['get', 'is_ramp'], 1], '#f43f5e',
        ['==', ['get', 'is_tunnel'], 1], '#a855f7',
        ['==', ['get', 'is_elevated'], 1], '#f59e0b',
        '#64748b',
      ];
    }
    return [
      'case',
      ['==', ['get', 'oneway'], 'closed'], '#64748b',
      [
        'match', ['get', 'road_class'],
        'freeway', '#f97316',
        'expressway', '#eab308',
        'major_road', '#38bdf8',
        'arterial', '#60a5fa',
        'collector', '#2dd4bf',
        'minor_road', '#94a3b8',
        'local', '#cbd5e1',
        'lane', '#a1a1aa',
        'alley', '#71717a',
        '#78716c',
      ],
    ];
  }

  function renderLegend(mode) {
    const itemsMap = {
      road_class: [
        ['#f97316', '國道'], ['#eab308', '快速道路'], ['#38bdf8', '主幹道'],
        ['#60a5fa', '次幹道'], ['#2dd4bf', '集散'], ['#cbd5e1', '一般/巷弄'], ['#dc2626', '測速'], ['#7e22ce', '科技執法'],
      ],
      scooter: [
        ['#10b981', '白牌可通行'], ['#22d3ee', '慢車道'], ['#ef4444', '白牌禁行'], ['#475569', '封閉'],
      ],
      bigbike: [
        ['#38bdf8', '大型重機可通行'], ['#ef4444', '大型重機禁行'], ['#475569', '封閉'],
      ],
      speed: [
        ['#a855f7', '≤30'], ['#38bdf8', '40'], ['#22c55e', '50'],
        ['#eab308', '60'], ['#f97316', '70–80'], ['#ef4444', '≥90 km/h'],
      ],
      structure: [
        ['#f59e0b', '高架橋'], ['#a855f7', '隧道 / 地下道'], ['#f43f5e', '匝道'], ['#64748b', '一般平面'],
      ],
    };
    const items = [...(itemsMap[mode] || itemsMap.road_class)];
    if ($('chkLegacyGhost') && $('chkLegacyGhost').checked) {
      items.push(['#f43f5e', '原圖資缺漏 (虛線)']);
      items.push(['#38bdf8', '原圖資已匹配 (虛線)']);
    }
    if ($('chkDiffOverlay') && $('chkDiffOverlay').checked) {
      items.push(['#ef4444', '重要路/匝道缺漏']);
      items.push(['#f97316', '槽化/分隔島']);
      items.push(['#eab308', '單雙向衝突']);
      items.push(['#a855f7', '車種權限']);
      items.push(['#3b82f6', '高架/速限']);
      items.push(['#ec4899', '具名道路缺漏']);
      if (state.diffCategories.has('new_major_in_osm')) {
        items.push(['#22c55e', 'OSM新闢路']);
      }
    }
    $('legendBox').innerHTML = items
      .map(([c, t]) => `<span class="legend-item"><span class="legend-swatch" style="background:${c}"></span>${esc(t)}</span>`)
      .join('');
  }

  // ---------------------------------------------------------------------------
  // Initialize MapLibre GL Map
  // ---------------------------------------------------------------------------
  const emptyFC = () => ({ type: 'FeatureCollection', features: [] });

  const map = new maplibregl.Map({
    container: 'map',
    center: [121.5438, 25.0419],
    zoom: 16,
    maxZoom: 20,
    minZoom: 7,
    keyboard: false,
    style: {
      version: 8,
      sources: {
        basemap: {
          type: 'raster',
          tiles: BASEMAPS.esri_dark.tiles,
          tileSize: 256,
          maxzoom: BASEMAPS.esri_dark.maxzoom,
          attribution: BASEMAPS.esri_dark.attribution,
        },
      },
      layers: [
        { id: 'basemap-layer', type: 'raster', source: 'basemap', paint: { 'raster-opacity': 0.92 } },
      ],
    },
  });

  map.addControl(new maplibregl.NavigationControl({ showCompass: true }), 'bottom-right');
  map.addControl(new maplibregl.ScaleControl({ unit: 'metric' }), 'bottom-right');

  map.on('load', () => {
    registerCanvasIcons(map);

    map.addSource('roads', { type: 'geojson', data: emptyFC() });
    map.addSource('nodes', { type: 'geojson', data: emptyFC() });
    map.addSource('hooks', { type: 'geojson', data: emptyFC() });
    map.addSource('tr-arcs', { type: 'geojson', data: emptyFC() });
    map.addSource('cameras', { type: 'geojson', data: emptyFC() });
    map.addSource('signals', { type: 'geojson', data: emptyFC() });
    map.addSource('jg-hulls', { type: 'geojson', data: emptyFC() });
    map.addSource('jg-centers', { type: 'geojson', data: emptyFC() });
    map.addSource('jg-selected-nodes', { type: 'geojson', data: emptyFC() });
    map.addSource('jg-selected-links', { type: 'geojson', data: emptyFC() });
    map.addSource('selected-road', { type: 'geojson', data: emptyFC() });
    map.addSource('selected-camera', { type: 'geojson', data: emptyFC() });
    map.addSource('draft-line', { type: 'geojson', data: emptyFC() });
    map.addSource('snap-target', { type: 'geojson', data: emptyFC() });
    map.addSource('tr-chain', { type: 'geojson', data: emptyFC() });
    map.addSource('tr-preview-candidate', { type: 'geojson', data: emptyFC() });
    map.addSource('merge-nodes-sel', { type: 'geojson', data: emptyFC() });
    map.addSource('merge-links-preview', { type: 'geojson', data: emptyFC() });
    map.addSource('route-car', { type: 'geojson', data: emptyFC() });
    map.addSource('route-bigbike', { type: 'geojson', data: emptyFC() });
    map.addSource('route-scooter', { type: 'geojson', data: emptyFC() });
    map.addSource('legacy-ghost', { type: 'geojson', data: emptyFC() });
    map.addSource('diff-clusters', { type: 'geojson', data: emptyFC() });
    map.addSource('diff-items', { type: 'geojson', data: emptyFC() });
    map.addSource('diff-points', { type: 'geojson', data: emptyFC() });
    map.addSource('diff-highlight', { type: 'geojson', data: emptyFC() });

    const widthExpr = [
      'interpolate', ['linear'], ['zoom'],
      11, ['match', ['get', 'road_class'], 'freeway', 3.5, 'expressway', 3, 'major_road', 2, 1.2],
      15, ['match', ['get', 'road_class'], 'freeway', 7.5, 'expressway', 6.5, 'major_road', 5.5, 'arterial', 4.8, 'collector', 4.2, 'minor_road', 3.5, 2.8],
      18, ['match', ['get', 'road_class'], 'freeway', 12, 'expressway', 10.5, 'major_road', 9, 'arterial', 8, 'collector', 7, 'minor_road', 5.8, 4.5],
    ];

    const casingWidthExpr = [
      'interpolate', ['linear'], ['zoom'],
      11, ['match', ['get', 'road_class'], 'freeway', 5.9, 'expressway', 5.4, 'major_road', 4.4, 3.6],
      15, ['match', ['get', 'road_class'], 'freeway', 9.9, 'expressway', 8.9, 'major_road', 7.9, 'arterial', 7.2, 'collector', 6.6, 'minor_road', 5.9, 5.2],
      18, ['match', ['get', 'road_class'], 'freeway', 14.4, 'expressway', 12.9, 'major_road', 11.4, 'arterial', 10.4, 'collector', 9.4, 'minor_road', 8.2, 6.9],
    ];

    map.addLayer({
      id: 'jg-hulls-fill',
      type: 'fill',
      source: 'jg-hulls',
      minzoom: 14.0,
      paint: {
        'fill-color': ['case', ['==', ['get', 'has_signal'], 1], '#38bdf8', '#a855f7'],
        'fill-opacity': 0.18,
      },
    });
    map.addLayer({
      id: 'jg-hulls-outline',
      type: 'line',
      source: 'jg-hulls',
      minzoom: 14.0,
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: {
        'line-color': ['case', ['==', ['get', 'has_signal'], 1], '#22d3ee', '#c084fc'],
        'line-width': 2.2,
        'line-dasharray': [2.2, 1.6],
        'line-opacity': 0.88,
      },
    });

    // Legacy ghost dashed overlay sits BELOW roads-casing so existing OSM roads remain crisp on top
    map.addLayer({
      id: 'legacy-ghost-matched',
      type: 'line',
      source: 'legacy-ghost',
      minzoom: 14.0,
      filter: ['==', ['get', 'matched'], true],
      layout: { 'line-cap': 'butt', 'line-join': 'round' },
      paint: {
        'line-color': '#38bdf8',
        'line-width': ['interpolate', ['linear'], ['zoom'], 14, 3.2, 17, 6.2],
        'line-dasharray': [2.2, 1.8],
        'line-opacity': 0.55,
      },
    });
    map.addLayer({
      id: 'legacy-ghost-missing',
      type: 'line',
      source: 'legacy-ghost',
      minzoom: 14.0,
      filter: ['==', ['get', 'matched'], false],
      layout: { 'line-cap': 'butt', 'line-join': 'round' },
      paint: {
        'line-color': '#f43f5e',
        'line-width': ['interpolate', ['linear'], ['zoom'], 14, 3.8, 17, 6.8],
        'line-dasharray': [2.4, 1.5],
        'line-opacity': 0.9,
      },
    });
    map.addLayer({
      id: 'legacy-ghost-arrows',
      type: 'symbol',
      source: 'legacy-ghost',
      minzoom: 15.2,
      filter: ['!=', ['get', 'ow_dir'], 0],
      layout: {
        'symbol-placement': 'line',
        'symbol-spacing': 90,
        'icon-image': 'oneway-arrow',
        'icon-size': 0.68,
        'icon-allow-overlap': true,
        'icon-ignore-placement': true,
        'icon-keep-upright': false,
        'icon-rotation-alignment': 'map',
        'icon-rotate': ['case', ['==', ['get', 'ow_dir'], -1], 180, 0],
      },
      paint: { 'icon-opacity': 0.72 },
    });

    map.addLayer({
      id: 'roads-casing',
      type: 'line',
      source: 'roads',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: {
        'line-color': ['case', ['==', ['get', 'is_custom'], true], '#facc15', '#020617'],
        'line-width': casingWidthExpr,
        'line-opacity': 0.85,
      },
    });

    map.addLayer({
      id: 'roads-fill',
      type: 'line',
      source: 'roads',
      filter: ['!=', ['get', 'oneway'], 'closed'],
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: {
        'line-color': getRoadColorExpr(state.colorMode),
        'line-width': widthExpr,
        'line-opacity': 0.94,
      },
    });

    map.addLayer({
      id: 'roads-closed',
      type: 'line',
      source: 'roads',
      filter: ['==', ['get', 'oneway'], 'closed'],
      layout: { 'line-cap': 'butt', 'line-join': 'round' },
      paint: {
        'line-color': '#ef4444',
        'line-width': widthExpr,
        'line-dasharray': [2, 2],
        'line-opacity': 0.78,
      },
    });

    map.addLayer({
      id: 'selected-road-glow',
      type: 'line',
      source: 'selected-road',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': '#38bdf8', 'line-width': 12, 'line-opacity': 0.45 },
    });
    map.addLayer({
      id: 'selected-road-core',
      type: 'line',
      source: 'selected-road',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': '#ffffff', 'line-width': 4, 'line-opacity': 0.98 },
    });
    map.addLayer({
      id: 'selected-road-arrows',
      type: 'symbol',
      source: 'selected-road',
      layout: {
        'symbol-placement': 'line',
        'symbol-spacing': 52,
        'icon-image': 'selected-dir-arrow',
        'icon-size': 1.0,
        'icon-allow-overlap': true,
        'icon-ignore-placement': true,
        'icon-keep-upright': false,
        'icon-rotation-alignment': 'map',
      },
    });

    map.addLayer({
      id: 'tr-chain-layer',
      type: 'line',
      source: 'tr-chain',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: {
        'line-color': ['match', ['get', 'role'], 'from', '#22d3ee', 'to', '#ef4444', '#f59e0b'],
        'line-width': 9,
        'line-opacity': 0.85,
      },
    });
    map.addLayer({
      id: 'tr-preview-candidate-layer',
      type: 'line',
      source: 'tr-preview-candidate',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: {
        'line-color': '#e879f9',
        'line-width': 11,
        'line-opacity': 0.85,
      },
    });
    map.addLayer({
      id: 'jg-selected-links-layer',
      type: 'line',
      source: 'jg-selected-links',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: {
        'line-color': '#c084fc',
        'line-width': 8,
        'line-opacity': 0.88,
      },
    });

    map.addLayer({
      id: 'route-car-layer',
      type: 'line',
      source: 'route-car',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': '#3b82f6', 'line-width': 9, 'line-opacity': 0.72 },
    });
    map.addLayer({
      id: 'route-bigbike-layer',
      type: 'line',
      source: 'route-bigbike',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': '#f97316', 'line-width': 6, 'line-opacity': 0.85 },
    });
    map.addLayer({
      id: 'route-scooter-layer',
      type: 'line',
      source: 'route-scooter',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': '#10b981', 'line-width': 3.5, 'line-opacity': 0.98 },
    });

    map.addLayer({
      id: 'draft-line-layer',
      type: 'line',
      source: 'draft-line',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': '#fde047', 'line-width': 5, 'line-dasharray': [2, 1.5] },
    });
    map.addLayer({
      id: 'snap-target-layer',
      type: 'circle',
      source: 'snap-target',
      paint: {
        'circle-radius': 13,
        'circle-color': 'rgba(16, 185, 129, 0.24)',
        'circle-stroke-color': '#34d399',
        'circle-stroke-width': 3,
      },
    });

    map.addLayer({
      id: 'roads-oneway-arrows',
      type: 'symbol',
      source: 'roads',
      minzoom: 14.2,
      filter: ['!=', ['get', 'ow_dir'], 0],
      layout: {
        'symbol-placement': 'line',
        'symbol-spacing': 72,
        'icon-image': 'oneway-arrow',
        'icon-size': 0.9,
        'icon-allow-overlap': true,
        'icon-ignore-placement': true,
        'icon-keep-upright': false,
        'icon-rotation-alignment': 'map',
        'icon-rotate': ['case', ['==', ['get', 'ow_dir'], -1], 180, 0],
      },
    });

    map.addLayer({
      id: 'tr-arcs-line',
      type: 'line',
      source: 'tr-arcs',
      minzoom: 15.2,
      filter: ['!=', ['get', 'is_timed'], true],
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': '#ef4444', 'line-width': 3.5, 'line-opacity': 0.92 },
    });
    map.addLayer({
      id: 'tr-arcs-line-timed',
      type: 'line',
      source: 'tr-arcs',
      minzoom: 15.2,
      filter: ['==', ['get', 'is_timed'], true],
      layout: { 'line-cap': 'butt', 'line-join': 'round' },
      paint: { 'line-color': '#f97316', 'line-width': 3.5, 'line-dasharray': [2, 1.5], 'line-opacity': 0.95 },
    });
    map.addLayer({
      id: 'tr-arcs-arrow',
      type: 'symbol',
      source: 'tr-arcs',
      minzoom: 15.5,
      layout: {
        'symbol-placement': 'line-center',
        'icon-image': ['case', ['==', ['get', 'is_timed'], true], 'tr-arrow-timed', 'tr-arrow'],
        'icon-size': 0.95,
        'icon-allow-overlap': true,
        'icon-keep-upright': false,
        'icon-rotation-alignment': 'map',
      },
    });

    map.addLayer({
      id: 'hooks-layer',
      type: 'symbol',
      source: 'hooks',
      minzoom: 14.8,
      layout: {
        'icon-image': 'hook-badge',
        'icon-size': 0.85,
        'icon-allow-overlap': true,
        'icon-ignore-placement': true,
      },
    });

    map.addLayer({
      id: 'signals-layer',
      type: 'symbol',
      source: 'signals',
      minzoom: 15.0,
      layout: {
        'icon-image': 'signal-icon',
        'icon-size': ['interpolate', ['linear'], ['zoom'], 15, 0.72, 18, 1.05],
        'icon-allow-overlap': true,
        'icon-ignore-placement': true,
      },
    });

    map.addLayer({
      id: 'jg-centers-nosig',
      type: 'symbol',
      source: 'jg-centers',
      minzoom: 14.2,
      filter: ['==', ['get', 'has_signal'], 0],
      layout: {
        'icon-image': 'jg-center-badge',
        'icon-size': ['interpolate', ['linear'], ['zoom'], 14.2, 0.75, 18, 1.05],
        'icon-allow-overlap': true,
        'icon-ignore-placement': true,
      },
    });

    map.addLayer({
      id: 'jg-signals-layer',
      type: 'symbol',
      source: 'jg-centers',
      minzoom: 14.5,
      filter: ['==', ['get', 'has_signal'], 1],
      layout: {
        'icon-image': 'jg-signal-icon',
        'icon-size': ['interpolate', ['linear'], ['zoom'], 14.5, 0.78, 18, 1.12],
        'icon-allow-overlap': true,
        'icon-ignore-placement': true,
      },
    });

    map.addLayer({
      id: 'jg-selected-nodes-layer',
      type: 'circle',
      source: 'jg-selected-nodes',
      paint: {
        'circle-radius': 8.5,
        'circle-color': '#22d3ee',
        'circle-stroke-color': '#ffffff',
        'circle-stroke-width': 2.5,
      },
    });

    map.addLayer({
      id: 'merge-links-preview-layer',
      type: 'line',
      source: 'merge-links-preview',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: { 'line-color': '#f43f5e', 'line-width': 8, 'line-dasharray': [1.5, 1.2], 'line-opacity': 0.92 },
    });

    map.addLayer({
      id: 'nodes-layer',
      type: 'circle',
      source: 'nodes',
      minzoom: 15.2,
      paint: {
        'circle-radius': ['interpolate', ['linear'], ['zoom'], 15.2, 3, 18, 5.5],
        'circle-color': '#f8fafc',
        'circle-stroke-color': '#0284c7',
        'circle-stroke-width': 1.8,
      },
    });

    map.addLayer({
      id: 'merge-nodes-sel-layer',
      type: 'circle',
      source: 'merge-nodes-sel',
      paint: {
        'circle-radius': 9,
        'circle-color': '#facc15',
        'circle-stroke-color': '#a855f7',
        'circle-stroke-width': 3,
      },
    });

    // Diff hotspot overlay layers (items at z>=14, clusters at z<14)
    map.addLayer({
      id: 'diff-items-glow',
      type: 'line',
      source: 'diff-items',
      minzoom: 14.0,
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: {
        'line-color': DIFF_COLOR_MATCH_EXPR,
        'line-width': ['interpolate', ['linear'], ['zoom'], 14, 9, 17, 15],
        'line-opacity': 0.34,
      },
    });
    map.addLayer({
      id: 'diff-items-line',
      type: 'line',
      source: 'diff-items',
      minzoom: 14.0,
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: {
        'line-color': DIFF_COLOR_MATCH_EXPR,
        'line-width': ['interpolate', ['linear'], ['zoom'], 14, 3.6, 17, 5.4],
        'line-opacity': 0.96,
      },
    });
    map.addLayer({
      id: 'diff-highlight-layer',
      type: 'line',
      source: 'diff-highlight',
      layout: { 'line-cap': 'round', 'line-join': 'round' },
      paint: {
        'line-color': '#fef08a',
        'line-width': 13,
        'line-opacity': 0.85,
      },
    });
    map.addLayer({
      id: 'diff-points-circle',
      type: 'circle',
      source: 'diff-points',
      minzoom: 14.0,
      paint: {
        'circle-radius': ['interpolate', ['linear'], ['zoom'], 14, 5.5, 17, 8],
        'circle-color': DIFF_COLOR_MATCH_EXPR,
        'circle-stroke-color': '#ffffff',
        'circle-stroke-width': 2,
        'circle-opacity': 0.96,
      },
    });
    map.addLayer({
      id: 'diff-clusters-circle',
      type: 'circle',
      source: 'diff-clusters',
      maxzoom: 14.0,
      paint: {
        'circle-radius': [
          'interpolate', ['linear'], ['get', 'count'],
          1, 13,
          10, 18,
          50, 25,
          200, 33,
          1000, 42,
        ],
        'circle-color': [
          'interpolate', ['linear'], ['get', 'count'],
          1, '#f59e0b',
          30, '#f97316',
          150, '#ef4444',
        ],
        'circle-opacity': 0.82,
        'circle-stroke-color': ['case', ['>', ['get', 'high_count'], 0], '#fef08a', '#ffffff'],
        'circle-stroke-width': ['case', ['>', ['get', 'high_count'], 0], 2.8, 1.8],
      },
    });
    map.addLayer({
      id: 'diff-clusters-count',
      type: 'symbol',
      source: 'diff-clusters',
      maxzoom: 14.0,
      layout: {
        'text-field': ['to-string', ['get', 'count']],
        'text-size': 12.5,
        'text-allow-overlap': true,
        'text-ignore-placement': true,
      },
      paint: {
        'text-color': '#ffffff',
        'text-halo-color': '#0b1120',
        'text-halo-width': 1.5,
      },
    });

    // Selected camera highlight ring
    map.addLayer({
      id: 'selected-camera-ring',
      type: 'circle',
      source: 'selected-camera',
      paint: {
        'circle-radius': 20,
        'circle-color': 'rgba(250, 204, 21, 0.25)',
        'circle-stroke-color': '#facc15',
        'circle-stroke-width': 3,
      },
    });

    // Enforcement cameras layer
    map.addLayer({
      id: 'cameras-layer',
      type: 'symbol',
      source: 'cameras',
      minzoom: 10.5,
      layout: {
        'icon-image': [
          'match', ['get', 'camera_type'],
          'ai_enforcement', 'cam-ai',
          'mobile_speed', 'cam-mobile',
          'section_start', 'cam-section',
          'section_end', 'cam-section',
          'red_light', 'cam-redlight',
          'cam-fixed',
        ],
        'icon-size': ['interpolate', ['linear'], ['zoom'], 11, 0.65, 15, 0.95, 18, 1.15],
        'icon-allow-overlap': true,
        'icon-ignore-placement': true,
      },
    });

    for (const lid of ['roads-fill', 'roads-closed', 'tr-arcs-line', 'tr-arcs-line-timed', 'hooks-layer', 'cameras-layer', 'signals-layer', 'jg-signals-layer', 'jg-centers-nosig', 'jg-hulls-fill', 'nodes-layer', 'diff-clusters-circle', 'diff-points-circle', 'diff-items-line', 'legacy-ghost-missing', 'legacy-ghost-matched']) {
      map.on('mouseenter', lid, () => {
        if (state.tool !== 'draw_road' && state.tool !== 'camera' && !state.jgRelocateMode) map.getCanvas().style.cursor = 'pointer';
      });
      map.on('mouseleave', lid, () => {
        map.getCanvas().style.cursor = (state.tool === 'draw_road' || state.tool === 'camera' || state.jgRelocateMode) ? 'crosshair' : '';
      });
    }

    renderDiffCategoryChips();
    renderLegend(state.colorMode);
    initMobileControlsSync();
    initMobileSheetGestures();
    pollStatusAndInit();
  });

  let lastHoverTs = 0;
  let panRafId = null;

  map.on('mousemove', (e) => {
    $('coordHud').textContent = `${e.lngLat.lat.toFixed(5)}, ${e.lngLat.lng.toFixed(5)}`;
    const now = performance.now();
    if (panRafId || now - lastHoverTs < 40) return;
    lastHoverTs = now;
    const hud = $('hoverHud');
    if (!hud || isMobileLayout()) return;
    const bbox = [[e.point.x - 6, e.point.y - 6], [e.point.x + 6, e.point.y + 6]];
    const queryLayers = ['cameras-layer', 'diff-clusters-circle', 'diff-points-circle', 'jg-signals-layer', 'jg-centers-nosig', 'signals-layer', 'tr-arcs-line', 'tr-arcs-line-timed', 'diff-items-line', 'nodes-layer', 'roads-fill', 'roads-closed', 'legacy-ghost-missing', 'legacy-ghost-matched', 'jg-hulls-fill']
      .filter((id) => map.getLayer(id));
    const hits = map.queryRenderedFeatures(bbox, { layers: queryLayers });
    if (!hits.length) {
      hud.classList.add('hidden');
      return;
    }
    const f = hits[0];
    const p = f.properties || {};
    let txt = '';
    if (f.layer.id === 'cameras-layer') {
      const spd = Number(p.speed_limit_kmh) > 0 ? ` · ${p.speed_limit_kmh}km/h` : '';
      txt = `📷 測速 #${p.camera_id} ${p.road_name || '(無路名)'}${spd}`;
    } else if (f.layer.id === 'diff-clusters-circle') {
      txt = `🔥 區域差異 ${p.count} 筆（高優先 ${p.high_count || 0}）· 點擊放大檢視`;
    } else if (f.layer.id === 'diff-points-circle' || f.layer.id === 'diff-items-line') {
      const cm = DIFF_CAT_MAP[p.category] || { icon: '⚠️', label: p.category };
      txt = `${cm.icon} ${cm.label} · ${p.title || ''}`;
    } else if (f.layer.id === 'legacy-ghost-missing' || f.layer.id === 'legacy-ghost-matched') {
      const rname = roadDisplayName(p.name, p.route_ref, p.link_id);
      const owTxt = onewayLabelZh(p.oneway);
      const spdTxt = p.oneway === 'backward' ? `${p.speed_bwd_kmh}km/h` : `${p.speed_fwd_kmh}km/h`;
      const veh = `汽${Number(p.allow_car) ? '✓' : '✗'}/重${Number(p.allow_bigbike) ? '✓' : '✗'}/白${Number(p.allow_scooter) ? '✓' : '✗'}`;
      const mTag = p.matched ? '已匹配' : '缺漏';
      txt = `[原圖資 #${p.link_id} ${mTag}] ${rname} · ${p.road_class} · ${owTxt} · ${spdTxt} · ${veh}`;
    } else if (f.layer.id === 'jg-signals-layer' || f.layer.id === 'jg-centers-nosig' || f.layer.id === 'jg-hulls-fill') {
      const sigTxt = Number(p.has_signal) ? '🚦 統一紅綠燈' : '無號誌';
      txt = `💠 複合路口 #${p.junction_id} ${p.name || ''}（${p.node_count || 0} 節點 · ${p.internal_link_count || 0} 短段 · ${sigTxt}）`;
    } else if (f.layer.id === 'signals-layer') {
      txt = `🚦 紅綠燈號誌 · ${p.road_names || `路口 #${p.node_id}`} (${p.signal_count || 1} 方向)`;
    } else if (f.layer.id === 'tr-arcs-line' || f.layer.id === 'tr-arcs-line-timed') {
      const kindTxt = p.is_timed ? '⏰ 限時禁轉' : '🔴 全天禁轉';
      txt = `${kindTxt} #${p.restriction_id} · ${p.from_name} → ${p.to_name}（${p.vehicles}｜${formatDaysZh(p.days)}｜${p.time_windows_text}）`;
    } else if (f.layer.id === 'nodes-layer') {
      txt = `⚪ 路口節點 #${p.node_id}`;
    } else {
      const rname = roadDisplayName(p.name, p.route_ref, p.link_id);
      const owTxt = onewayLabelZh(p.oneway);
      const spdTxt = p.oneway === 'backward' ? `${p.speed_bwd_kmh}km/h` : `${p.speed_fwd_kmh}km/h`;
      const lenTxt = p.length_m ? ` · ${p.length_m}m` : '';
      txt = `${rname} #${p.link_id} · ${owTxt} · ${spdTxt}${lenTxt}`;
    }
    hud.textContent = txt;
    hud.classList.remove('hidden');
  });

  map.on('mouseout', () => {
    const hud = $('hoverHud');
    if (hud) hud.classList.add('hidden');
  });

  map.on('moveend', () => {
    $('zoomHud').textContent = `Z ${map.getZoom().toFixed(1)}`;
    if (!panRafId) {
      scheduleViewportFetch();
      scheduleDiffViewportFetch();
    }
  });

  // ---------------------------------------------------------------------------
  // Status & Viewport Fetching
  // ---------------------------------------------------------------------------
  async function pollStatusAndInit() {
    try {
      const st = await apiGet('/api/status');
      updateStatusUI(st);
      if (!st.index_ready) {
        $('indexOverlay').classList.remove('hidden');
        $('indexMsg').textContent = st.index_message || '建立索引中...';
        $('indexBar').style.width = `${Math.max(4, Math.round((st.index_progress || 0) * 100))}%`;
        setTimeout(pollStatusAndInit, 700);
      } else {
        $('indexOverlay').classList.add('hidden');
        state.indexReady = true;
        fetchViewport();
        loadOverridesList();
        loadReportsList(false);
        loadPublishReleases(false);
        loadDiffSummary();
      }
    } catch (err) {
      $('statusSub').textContent = `無法連線：${err.message}`;
      setTimeout(pollStatusAndInit, 1500);
    }
  }

  function updateStatusUI(st) {
    if (st.stats && st.stats.links != null) {
      const gpkgLabel = st.stats.gpkg_name ? `${st.stats.gpkg_name} · ` : '';
      const cams = st.stats.cameras != null ? ` · ${st.stats.cameras.toLocaleString()} 測速` : '';
      $('statusSub').textContent = `${gpkgLabel}${st.stats.links.toLocaleString()} 路段${cams} · ${st.stats.turn_restrictions.toLocaleString()} 禁轉`;
      if (st.stats.gpkg_name && $('buildGpkgName')) {
        $('buildGpkgName').textContent = st.stats.gpkg_name;
      }
    }
    const undoN = st.undo_count || 0;
    $('undoBadge').textContent = String(undoN);
    $('btnUndo').disabled = !(undoN > 0);
    $('mobileUndoBadge').textContent = String(undoN);
    $('btnMobileUndo').disabled = !(undoN > 0);
    $('ovCountBadge').textContent = String(st.active_overrides || 0);
    if (st.pending_reports != null) {
      $('repCountBadge').textContent = String(st.pending_reports);
    }
    state.authRequired = !!st.auth_required;
    if (st.auth_required) {
      $('authControls').classList.remove('hidden');
      $('btnMobileLogout').classList.remove('hidden');
      $('authUserBadge').textContent = `👤 ${st.username || 'admin'}`;
    } else {
      $('authControls').classList.add('hidden');
      $('btnMobileLogout').classList.add('hidden');
    }
  }

  function scheduleViewportFetch() {
    if (!state.indexReady) return;
    if (state.fetchTimer) clearTimeout(state.fetchTimer);
    state.fetchTimer = setTimeout(fetchViewport, 160);
  }

  function buildJunctionHullFeature(jgFeat) {
    const p = jgFeat.properties || {};
    const rawPts = Array.isArray(p.node_coords) ? p.node_coords.filter((c) => Array.isArray(c) && c.length >= 2) : [];
    const center = (jgFeat.geometry && jgFeat.geometry.coordinates) || (rawPts[0] || [121.54, 25.04]);
    const cosLat = Math.max(0.2, Math.cos((center[1] * Math.PI) / 180));
    const padLon = (m) => m / (111320 * cosLat);
    const padLat = (m) => m / 111132;

    const makeCircleRing = (cx, cy, rM, segs = 14) => {
      const ring = [];
      const rx = padLon(rM);
      const ry = padLat(rM);
      for (let i = 0; i <= segs; i++) {
        const a = (i / segs) * Math.PI * 2;
        ring.push([Number((cx + Math.cos(a) * rx).toFixed(6)), Number((cy + Math.sin(a) * ry).toFixed(6))]);
      }
      return ring;
    };

    const makeCapsuleRing = (a, b, halfW = 6.5) => {
      const dx = (b[0] - a[0]) * 111320 * cosLat;
      const dy = (b[1] - a[1]) * 111132;
      const len = Math.hypot(dx, dy);
      if (len < 1.0) return makeCircleRing((a[0] + b[0]) / 2, (a[1] + b[1]) / 2, halfW);
      const ux = dx / len;
      const uy = dy / len;
      const nx = -uy;
      const ny = ux;
      const ext = halfW;
      const aExt = [a[0] - padLon(ux * ext), a[1] - padLat(uy * ext)];
      const bExt = [b[0] + padLon(ux * ext), b[1] + padLat(uy * ext)];
      const p1 = [aExt[0] + padLon(nx * halfW), aExt[1] + padLat(ny * halfW)];
      const p2 = [bExt[0] + padLon(nx * halfW), bExt[1] + padLat(ny * halfW)];
      const p3 = [bExt[0] - padLon(nx * halfW), bExt[1] - padLat(ny * halfW)];
      const p4 = [aExt[0] - padLon(nx * halfW), aExt[1] - padLat(ny * halfW)];
      return [p1, p2, p3, p4, p1].map(([x, y]) => [Number(x.toFixed(6)), Number(y.toFixed(6))]);
    };

    let ring;
    if (rawPts.length < 2) {
      ring = makeCircleRing(center[0], center[1], 7.5);
    } else if (rawPts.length === 2) {
      ring = makeCapsuleRing(rawPts[0], rawPts[1], 6.5);
    } else {
      // 2D Andrew's Monotone Chain convex hull
      const pts = [...rawPts].sort((a, b) => (a[0] !== b[0] ? a[0] - b[0] : a[1] - b[1]));
      const cross = (o, a, b) => (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
      const lower = [];
      for (const pt of pts) {
        while (lower.length >= 2 && cross(lower[lower.length - 2], lower[lower.length - 1], pt) <= 0) lower.pop();
        lower.push(pt);
      }
      const upper = [];
      for (let i = pts.length - 1; i >= 0; i--) {
        const pt = pts[i];
        while (upper.length >= 2 && cross(upper[upper.length - 2], upper[upper.length - 1], pt) <= 0) upper.pop();
        upper.push(pt);
      }
      const hull = lower.slice(0, -1).concat(upper.slice(0, -1));
      if (hull.length < 3) {
        ring = makeCapsuleRing(pts[0], pts[pts.length - 1], 6.5);
      } else {
        const cx = hull.reduce((s, q) => s + q[0], 0) / hull.length;
        const cy = hull.reduce((s, q) => s + q[1], 0) / hull.length;
        const expanded = hull.map((q) => {
          const vx = (q[0] - cx) * 111320 * cosLat;
          const vy = (q[1] - cy) * 111132;
          const d = Math.hypot(vx, vy) || 1;
          return [
            Number((q[0] + padLon((vx / d) * 6.0)).toFixed(6)),
            Number((q[1] + padLat((vy / d) * 6.0)).toFixed(6)),
          ];
        });
        expanded.push(expanded[0]);
        ring = expanded;
      }
    }

    return {
      type: 'Feature',
      id: p.junction_id,
      geometry: { type: 'Polygon', coordinates: [ring] },
      properties: {
        junction_id: p.junction_id,
        name: p.name || '',
        has_signal: Number(p.has_signal || 0),
        node_count: Number(p.node_count || rawPts.length),
        internal_link_count: Number(p.internal_link_count || 0),
      },
    };
  }

  async function fetchViewport() {
    if (!state.indexReady) return;
    const b = map.getBounds();
    const z = map.getZoom();
    const wantNodes = $('chkNodes').checked || state.tool === 'edit_geom' || state.tool === 'draw_road' || state.tool === 'merge_nodes' || state.tool === 'junction_group';
    const wantTR = $('chkTR').checked;
    const wantCams = $('chkCameras').checked || state.tool === 'camera';
    const wantSignals = $('chkSignals') ? $('chkSignals').checked : true;
    const wantJG = $('chkJunctionGroups') ? $('chkJunctionGroups').checked : true;
    const qs = new URLSearchParams({
      min_lon: b.getWest().toFixed(6),
      min_lat: b.getSouth().toFixed(6),
      max_lon: b.getEast().toFixed(6),
      max_lat: b.getNorth().toFixed(6),
      zoom: z.toFixed(2),
      nodes: wantNodes ? '1' : '0',
      tr: wantTR ? '1' : '0',
      cameras: wantCams ? '1' : '0',
      signals: wantSignals ? '1' : '0',
      jg: wantJG ? '1' : '0',
    });
    try {
      const data = await apiGet(`/api/viewport?${qs.toString()}`);
      if (!data.ready) return;
      state.viewportData = data;
      state.nodesIndex = (data.nodes && data.nodes.features) || [];
      map.getSource('roads').setData(data.links);
      map.getSource('nodes').setData(wantNodes ? data.nodes : emptyFC());
      map.getSource('hooks').setData($('chkHooks').checked ? data.hooks : emptyFC());
      map.getSource('tr-arcs').setData(wantTR ? data.turn_restrictions : emptyFC());
      map.getSource('cameras').setData(wantCams && data.cameras ? data.cameras : emptyFC());
      if (map.getSource('signals')) {
        map.getSource('signals').setData(wantSignals && data.signals ? data.signals : emptyFC());
      }
      const jgFC = (data.junction_groups && data.junction_groups.features) ? data.junction_groups : emptyFC();
      if (map.getSource('jg-centers')) {
        map.getSource('jg-centers').setData(jgFC);
      }
      if (map.getSource('jg-hulls')) {
        map.getSource('jg-hulls').setData(
          wantJG ? { type: 'FeatureCollection', features: jgFC.features.map(buildJunctionHullFeature) } : emptyFC()
        );
      }
      if (map.getLayer('jg-hulls-fill')) map.setLayoutProperty('jg-hulls-fill', 'visibility', wantJG ? 'visible' : 'none');
      if (map.getLayer('jg-hulls-outline')) map.setLayoutProperty('jg-hulls-outline', 'visibility', wantJG ? 'visible' : 'none');
      if (map.getLayer('jg-centers-nosig')) map.setLayoutProperty('jg-centers-nosig', 'visibility', wantJG ? 'visible' : 'none');
      if (map.getLayer('jg-signals-layer')) map.setLayoutProperty('jg-signals-layer', 'visibility', wantSignals ? 'visible' : 'none');

      const camTxt = data.camera_count ? ` · ${data.camera_count} 測速` : '';
      const sigTxt = data.signal_count ? ` · ${data.signal_count} 號誌` : '';
      const jgTxt = data.junction_group_count ? ` · ${data.junction_group_count} 複合路口` : '';
      $('linkCountHud').textContent = `${data.link_count.toLocaleString()} 路段${camTxt}${sigTxt}${jgTxt}${data.truncated ? ' (放大)' : ''}`;
      if (state.selectedLinkId != null) {
        const feat = data.links.features.find((f) => f.properties.link_id === state.selectedLinkId);
        if (feat) {
          map.getSource('selected-road').setData({ type: 'FeatureCollection', features: [feat] });
        }
      }
      if (state.selectedCameraId != null && data.cameras) {
        const cfeat = data.cameras.features.find((f) => f.properties.camera_id === state.selectedCameraId);
        if (cfeat) {
          map.getSource('selected-camera').setData({ type: 'FeatureCollection', features: [cfeat] });
        }
      }
      if (state.tool === 'merge_nodes') {
        updateMergeNodesOverlay();
      }
      if (state.tool === 'junction_group') {
        updateJGDraftOverlay();
      }
    } catch (e) {
      console.error('Viewport fetch error:', e);
    }
  }

  async function refreshStatus() {
    try {
      const st = await apiGet('/api/status');
      updateStatusUI(st);
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // Tool Switching & Map Click Dispatch
  // ---------------------------------------------------------------------------
  function clearDraftMarkers() {
    for (const m of state.vertexMarkers) m.remove();
    state.vertexMarkers = [];
    state.selectedVertexIdx = null;
    if (map.getSource('draft-line')) map.getSource('draft-line').setData(emptyFC());
    if (map.getSource('snap-target')) map.getSource('snap-target').setData(emptyFC());
  }

  function clearCameraDraftMarkers() {
    if (state.newCamMarker) { state.newCamMarker.remove(); state.newCamMarker = null; }
    if (state.moveCamMarker) { state.moveCamMarker.remove(); state.moveCamMarker = null; }
  }

  function clearSelectedLinkVisuals() {
    if (state.selectedEndMarkerA) { state.selectedEndMarkerA.remove(); state.selectedEndMarkerA = null; }
    if (state.selectedEndMarkerB) { state.selectedEndMarkerB.remove(); state.selectedEndMarkerB = null; }
    if (map.getSource('selected-road')) map.getSource('selected-road').setData(emptyFC());
  }

  function showSelectedLinkVisuals(detail) {
    clearSelectedLinkVisuals();
    if (!detail || !detail.coords || detail.coords.length < 2) return;
    map.getSource('selected-road').setData({
      type: 'FeatureCollection',
      features: [{ type: 'Feature', geometry: { type: 'LineString', coordinates: detail.coords }, properties: { link_id: detail.link_id } }],
    });
    const pA = detail.coords[0];
    const pB = detail.coords[detail.coords.length - 1];
    const elA = document.createElement('div');
    elA.className = 'road-end-a';
    elA.textContent = 'A 起點';
    state.selectedEndMarkerA = new maplibregl.Marker({ element: elA, anchor: 'bottom', offset: [0, -6] }).setLngLat(pA).addTo(map);
    const elB = document.createElement('div');
    elB.className = 'road-end-b';
    elB.textContent = 'B 終點';
    state.selectedEndMarkerB = new maplibregl.Marker({ element: elB, anchor: 'bottom', offset: [0, -6] }).setLngLat(pB).addTo(map);
  }

  function clearMergeSelection() {
    state.mergeNodeIds = [];
    if (map.getSource('merge-nodes-sel')) map.getSource('merge-nodes-sel').setData(emptyFC());
    if (map.getSource('merge-links-preview')) map.getSource('merge-links-preview').setData(emptyFC());
  }

  function clearSelectedJunctionVisuals() {
    state.jgRelocateMode = false;
    if (map.getSource('jg-selected-nodes')) map.getSource('jg-selected-nodes').setData(emptyFC());
    if (map.getSource('jg-selected-links')) map.getSource('jg-selected-links').setData(emptyFC());
  }

  function showSelectedJunctionVisuals(jg) {
    if (!jg) {
      clearSelectedJunctionVisuals();
      return;
    }
    const nodeFeats = (jg.nodes || []).map((n) => ({
      type: 'Feature',
      geometry: { type: 'Point', coordinates: [n.lon, n.lat] },
      properties: { node_id: n.node_id },
    }));
    const linkFeats = (jg.internal_links || [])
      .filter((l) => Array.isArray(l.coords) && l.coords.length >= 2)
      .map((l) => ({
        type: 'Feature',
        geometry: { type: 'LineString', coordinates: l.coords },
        properties: { link_id: l.link_id },
      }));
    if (map.getSource('jg-selected-nodes')) {
      map.getSource('jg-selected-nodes').setData({ type: 'FeatureCollection', features: nodeFeats });
    }
    if (map.getSource('jg-selected-links')) {
      map.getSource('jg-selected-links').setData({ type: 'FeatureCollection', features: linkFeats });
    }
  }

  function clearJGDraft() {
    state.jgDraftNodeIds = [];
    if (state.selectedJunctionDetail) {
      showSelectedJunctionVisuals(state.selectedJunctionDetail);
    } else {
      clearSelectedJunctionVisuals();
    }
  }

  function resetTRState() {
    state.trFromLink = null;
    state.trToLink = null;
    state.trSignedPath = [];
    state.trResolveInfo = null;
    state.trCandidates = [];
    state.trSelectedCandIdx = null;
    state.trResolving = false;
    state.trChainIds = [];
    state.trChainFeatures = [];
    if (map.getSource('tr-chain')) map.getSource('tr-chain').setData(emptyFC());
    if (map.getSource('tr-preview-candidate')) map.getSource('tr-preview-candidate').setData(emptyFC());
  }

  function previewTRCandidate(cand) {
    if (!map.getSource('tr-preview-candidate')) return;
    if (!cand || !Array.isArray(cand.coords_list)) {
      map.getSource('tr-preview-candidate').setData(emptyFC());
      return;
    }
    const feats = cand.coords_list
      .filter((c) => Array.isArray(c) && c.length >= 2)
      .map((coords, i) => ({
        type: 'Feature',
        geometry: { type: 'LineString', coordinates: coords },
        properties: { idx: i },
      }));
    map.getSource('tr-preview-candidate').setData({ type: 'FeatureCollection', features: feats });
  }

  function applyTRCandidate(cand, candIdx) {
    if (!cand) return;
    state.trSelectedCandIdx = candIdx;
    state.trSignedPath = [...(cand.signed_path || [])];
    state.trChainIds = [...(cand.link_ids || [])];
    const names = cand.link_names || [];
    const coordsList = cand.coords_list || [];
    state.trChainFeatures = state.trChainIds.map((lid, i) => ({
      type: 'Feature',
      geometry: { type: 'LineString', coordinates: coordsList[i] || [] },
      properties: { link_id: lid, name: names[i] || `#${lid}` },
    }));
    previewTRCandidate(null);
    updateTRChainOverlay();
    renderToolPanel();
  }

  function clearRoutePins() {
    if (state.routePinA) { state.routePinA.remove(); state.routePinA = null; }
    if (state.routePinB) { state.routePinB.remove(); state.routePinB = null; }
    state.routeA = null;
    state.routeB = null;
    state.routeResult = null;
    state.routeLoading = false;
    for (const s of ['route-car', 'route-bigbike', 'route-scooter']) {
      if (map.getSource(s)) map.getSource(s).setData(emptyFC());
    }
  }

  function placeRouteMarker(which, lon, lat) {
    const isA = which === 'A';
    if (isA && state.routePinA) { state.routePinA.remove(); state.routePinA = null; }
    if (!isA && state.routePinB) { state.routePinB.remove(); state.routePinB = null; }
    const el = document.createElement('div');
    el.className = isA ? 'pin-a' : 'pin-b';
    el.textContent = isA ? 'A' : 'B';
    el.title = isA ? '拖曳微調起點 A（放開自動重新試算）' : '拖曳微調終點 B（放開自動重新試算）';
    const mk = new maplibregl.Marker({ element: el, draggable: true }).setLngLat([lon, lat]).addTo(map);
    mk.on('dragend', () => {
      const ll = mk.getLngLat();
      if (isA) state.routeA = { lon: ll.lng, lat: ll.lat };
      else state.routeB = { lon: ll.lng, lat: ll.lat };
      if (state.routeA && state.routeB) runRouteTest();
      else renderToolPanel();
    });
    if (isA) state.routePinA = mk;
    else state.routePinB = mk;
  }

  function applyRouteVisibility() {
    const activeCount = ['car', 'bigbike', 'scooter'].filter((k) => state.routeVisible[k]).length;
    const widths = { car: activeCount === 1 ? 8 : 9, bigbike: activeCount === 1 ? 7.5 : 6, scooter: activeCount === 1 ? 7 : 3.8 };
    const opacities = { car: activeCount === 1 ? 0.94 : 0.72, bigbike: activeCount === 1 ? 0.96 : 0.86, scooter: 0.98 };
    for (const veh of ['car', 'bigbike', 'scooter']) {
      const lid = `route-${veh}-layer`;
      if (!map.getLayer(lid)) continue;
      const vis = state.routeVisible[veh] ? 'visible' : 'none';
      map.setLayoutProperty(lid, 'visibility', vis);
      map.setPaintProperty(lid, 'line-width', widths[veh]);
      map.setPaintProperty(lid, 'line-opacity', opacities[veh]);
    }
  }

  function setTool(tool) {
    state.tool = tool;
    document.querySelectorAll('.tool-btn').forEach((b) => {
      b.classList.toggle('active', b.dataset.tool === tool);
    });
    $('toolHint').textContent = TOOL_HINTS[tool] || '';
    map.getCanvas().style.cursor = (tool === 'draw_road' || tool === 'camera') ? 'crosshair' : '';

    clearDraftMarkers();
    if (tool !== 'camera') {
      state.newCamDraft = null;
      clearCameraDraftMarkers();
    }
    if (tool !== 'turn_restriction') {
      resetTRState();
    }
    if (tool !== 'merge_nodes') {
      clearMergeSelection();
    }
    if (tool !== 'junction_group') {
      clearJGDraft();
    }
    if (tool !== 'select') {
      state.jgRelocateMode = false;
    }
    if (tool !== 'draw_road') {
      state.drawCoords = [];
    }

    switchTab('inspector');
    renderToolPanel();

    if (tool === 'edit_geom' && state.selectedLinkDetail) {
      beginGeometryEdit(state.selectedLinkDetail);
    }
    if (tool === 'edit_geom' || tool === 'draw_road' || tool === 'camera' || tool === 'merge_nodes' || tool === 'junction_group') {
      fetchViewport();
    }
    if (isMobileLayout() && ['draw_road', 'split', 'flip_oneway', 'camera', 'merge_nodes', 'junction_group'].includes(tool)) {
      setSheetState('collapsed', TOOL_HINTS[tool].slice(0, 26) + '...');
    }
  }

  function pickCameraFeatureAt(point) {
    const r = isMobileLayout() ? 18 : 12;
    const bbox = [[point.x - r, point.y - r], [point.x + r, point.y + r]];
    const hits = map.queryRenderedFeatures(bbox, { layers: ['cameras-layer'] });
    return hits.length ? hits[0] : null;
  }

  function pickSignalFeatureAt(point) {
    if (!map.getLayer('signals-layer')) return null;
    const r = isMobileLayout() ? 16 : 11;
    const bbox = [[point.x - r, point.y - r], [point.x + r, point.y + r]];
    const hits = map.queryRenderedFeatures(bbox, { layers: ['signals-layer'] });
    return hits.length ? hits[0] : null;
  }

  function pickJunctionCenterAt(point) {
    const layers = ['jg-signals-layer', 'jg-centers-nosig'].filter((id) => map.getLayer(id));
    if (!layers.length) return null;
    const r = isMobileLayout() ? 18 : 13;
    const bbox = [[point.x - r, point.y - r], [point.x + r, point.y + r]];
    const hits = map.queryRenderedFeatures(bbox, { layers });
    return hits.length ? hits[0] : null;
  }

  function pickJunctionHullAt(point) {
    if (!map.getLayer('jg-hulls-fill')) return null;
    const hits = map.queryRenderedFeatures(point, { layers: ['jg-hulls-fill'] });
    return hits.length ? hits[0] : null;
  }

  function pickNodeFeatureAt(point) {
    if (!map.getLayer('nodes-layer')) return null;
    const r = isMobileLayout() ? 16 : 11;
    const bbox = [[point.x - r, point.y - r], [point.x + r, point.y + r]];
    const hits = map.queryRenderedFeatures(bbox, { layers: ['nodes-layer'] });
    return hits.length ? hits[0] : null;
  }

  function pickRoadFeatureAt(point) {
    const r = isMobileLayout() ? 12 : 7;
    const bbox = [[point.x - r, point.y - r], [point.x + r, point.y + r]];
    const hits = map.queryRenderedFeatures(bbox, { layers: ['roads-fill', 'roads-closed'] });
    return hits.length ? hits[0] : null;
  }

  function pickTRFeatureAt(point) {
    const r = isMobileLayout() ? 12 : 8;
    const bbox = [[point.x - r, point.y - r], [point.x + r, point.y + r]];
    const trLayers = ['tr-arcs-line', 'tr-arcs-line-timed', 'tr-arcs-arrow'].filter((id) => map.getLayer(id));
    const hits = map.queryRenderedFeatures(bbox, { layers: trLayers });
    return hits.length ? hits[0] : null;
  }

  function findNearestLoadedNode(lon, lat, maxMeters = 14) {
    let best = null;
    let bestD = maxMeters;
    const cosLat = Math.cos((lat * Math.PI) / 180);
    for (const nf of state.nodesIndex) {
      const [nlon, nlat] = nf.geometry.coordinates;
      const dx = (nlon - lon) * 111320 * cosLat;
      const dy = (nlat - lat) * 111132;
      const d = Math.hypot(dx, dy);
      if (d <= bestD) {
        bestD = d;
        best = { node_id: nf.properties.node_id, lon: nlon, lat: nlat };
      }
    }
    return best;
  }

  function findSnapNodeForEndpoint(lon, lat, opts = {}) {
    const maxPx = opts.maxPx ?? 16;
    const maxMeters = opts.maxMeters ?? 12;
    const origMaxPx = opts.origMaxPx ?? 10;
    const excludeSet = new Set((opts.excludeNodeIds || []).map((v) => Number(v)));
    const origId = opts.originalNodeId != null ? Number(opts.originalNodeId) : null;

    const curPx = map.project([lon, lat]);
    const cosLat = Math.cos((lat * Math.PI) / 180);
    let bestOther = null;
    let bestOtherPx = maxPx;
    let bestOrig = null;
    let bestOrigPx = origMaxPx;

    for (const nf of state.nodesIndex || []) {
      const nid = Number(nf.properties.node_id);
      if (excludeSet.has(nid)) continue;
      const [nlon, nlat] = nf.geometry.coordinates;
      const geoD = Math.hypot((nlon - lon) * 111320 * cosLat, (nlat - lat) * 111132);
      if (geoD > maxMeters) continue;
      const nPx = map.project([nlon, nlat]);
      const pxD = Math.hypot(nPx.x - curPx.x, nPx.y - curPx.y);
      if (nid === origId) {
        if (pxD <= bestOrigPx) {
          bestOrigPx = pxD;
          bestOrig = { node_id: nid, lon: nlon, lat: nlat, dist_m: geoD, px: pxD };
        }
      } else if (pxD <= bestOtherPx) {
        bestOtherPx = pxD;
        bestOther = { node_id: nid, lon: nlon, lat: nlat, dist_m: geoD, px: pxD };
      }
    }
    return bestOther || bestOrig;
  }

  map.on('click', async (e) => {
    if (state.isDraggingVertex || (performance.now() - state.lastVertexDragEndTs) < 320) {
      return;
    }
    const { lng, lat } = e.lngLat;

    // 0. Clicking a diff hotspot cluster bubble (z < 14) smoothly zooms in
    if ($('chkDiffOverlay') && $('chkDiffOverlay').checked && map.getZoom() < 14.0 && map.getLayer('diff-clusters-circle')) {
      const clHits = map.queryRenderedFeatures(
        [[e.point.x - 10, e.point.y - 10], [e.point.x + 10, e.point.y + 10]],
        { layers: ['diff-clusters-circle'] }
      );
      if (clHits.length) {
        const cp = clHits[0].properties || {};
        const minLon = Number(cp.min_lon);
        const minLat = Number(cp.min_lat);
        const maxLon = Number(cp.max_lon);
        const maxLat = Number(cp.max_lat);
        if (Number.isFinite(minLon) && Number.isFinite(maxLon) && (Math.abs(maxLon - minLon) > 1e-4 || Math.abs(maxLat - minLat) > 1e-4)) {
          map.fitBounds([[minLon, minLat], [maxLon, maxLat]], { padding: 72, maxZoom: Math.max(map.getZoom() + 2.5, 14.6) });
        } else {
          map.flyTo({ center: clHits[0].geometry.coordinates, zoom: Math.max(map.getZoom() + 2.4, 14.6) });
        }
        return;
      }
    }

    // 1. Camera Tool (click existing camera to edit, or empty space to place new camera)
    if (state.tool === 'camera') {
      const camHit = pickCameraFeatureAt(e.point);
      if (camHit) {
        await selectCamera(Number(camHit.properties.camera_id));
        return;
      }
      beginNewCameraDraft({ lon: lng, lat });
      return;
    }

    // 2. Draw Road tool
    if (state.tool === 'draw_road') {
      const snap = findNearestLoadedNode(lng, lat, 13);
      const pt = snap ? [snap.lon, snap.lat] : [lng, lat];
      state.drawCoords.push(pt);
      renderDrawRoadDraft();
      renderToolPanel();
      return;
    }

    // 2b. Merge Nodes tool (click node to toggle, or click short link to add both endpoints)
    if (state.tool === 'merge_nodes') {
      const nodeHit = pickNodeFeatureAt(e.point);
      if (nodeHit) {
        const nid = Number(nodeHit.properties.node_id);
        const idx = state.mergeNodeIds.indexOf(nid);
        if (idx >= 0) state.mergeNodeIds.splice(idx, 1);
        else state.mergeNodeIds.push(nid);
        updateMergeNodesOverlay();
        renderToolPanel();
        return;
      }
      const roadHit = pickRoadFeatureAt(e.point);
      if (roadHit) {
        const u = Number(roadHit.properties.from_node);
        const v = Number(roadHit.properties.to_node);
        const rnm = roadDisplayName(roadHit.properties.name, roadHit.properties.route_ref, roadHit.properties.link_id);
        let added = 0;
        for (const nid of [u, v]) {
          if (nid && !state.mergeNodeIds.includes(nid)) {
            state.mergeNodeIds.push(nid);
            added += 1;
          }
        }
        if (added > 0) {
          showToast(`已自動選取「${rnm}」的兩端點 (#${u}, #${v})`);
        }
        updateMergeNodesOverlay();
        renderToolPanel();
        if (isMobileLayout() && state.mergeNodeIds.length >= 2) {
          setSheetState('half', `已選 ${state.mergeNodeIds.length} 個節點準備合併`);
        }
        return;
      }
      if (map.getZoom() < 15.2) {
        showToast('請放大至 Zoom 15.2 以上以顯示路口節點', true);
      }
      return;
    }

    // 2c. Junction Group Creation tool (click node to toggle, or click internal short link to add both endpoints)
    if (state.tool === 'junction_group') {
      const nodeHit = pickNodeFeatureAt(e.point);
      if (nodeHit) {
        const nid = Number(nodeHit.properties.node_id);
        const idx = state.jgDraftNodeIds.indexOf(nid);
        if (idx >= 0) state.jgDraftNodeIds.splice(idx, 1);
        else state.jgDraftNodeIds.push(nid);
        updateJGDraftOverlay();
        renderToolPanel();
        return;
      }
      const roadHit = pickRoadFeatureAt(e.point);
      if (roadHit) {
        const u = Number(roadHit.properties.from_node);
        const v = Number(roadHit.properties.to_node);
        const rnm = roadDisplayName(roadHit.properties.name, roadHit.properties.route_ref, roadHit.properties.link_id);
        let added = 0;
        for (const nid of [u, v]) {
          if (nid && !state.jgDraftNodeIds.includes(nid)) {
            state.jgDraftNodeIds.push(nid);
            added += 1;
          }
        }
        if (added > 0) {
          showToast(`已自動選取短段「${rnm}」的兩端點 (#${u}, #${v})`);
        }
        updateJGDraftOverlay();
        renderToolPanel();
        if (isMobileLayout() && state.jgDraftNodeIds.length >= 2) {
          setSheetState('half', `已選 ${state.jgDraftNodeIds.length} 個節點準備建立複合路口`);
        }
        return;
      }
      const jgHit = pickJunctionCenterAt(e.point);
      if (jgHit) {
        await selectJunctionGroup(Number(jgHit.properties.junction_id));
        return;
      }
      if (map.getZoom() < 15.2) {
        showToast('請放大至 Zoom 15.2 以上以顯示路口節點', true);
      }
      return;
    }

    // 3. Route Test tool (draggable A/B pins)
    if (state.tool === 'route_test') {
      if (!state.routeA || (state.routeA && state.routeB)) {
        clearRoutePins();
        state.routeA = { lon: lng, lat };
        placeRouteMarker('A', lng, lat);
        renderToolPanel();
      } else {
        state.routeB = { lon: lng, lat };
        placeRouteMarker('B', lng, lat);
        await runRouteTest();
      }
      return;
    }

    // 4. In select mode: first check if relocating a junction group center point
    if (state.tool === 'select' && state.jgRelocateMode && state.selectedJunctionId != null) {
      const jid = state.selectedJunctionId;
      state.jgRelocateMode = false;
      map.getCanvas().style.cursor = '';
      $('toolHint').textContent = TOOL_HINTS.select;
      const res = await apiPost('/api/junction_group/update', {
        junction_id: jid,
        center_lon: Number(lng.toFixed(6)),
        center_lat: Number(lat.toFixed(6)),
        note: `移動複合路口 #${jid} 號誌中心點`,
      });
      if (res.ok) {
        showToast(`已更新複合路口 #${jid} 號誌中心點 (${lat.toFixed(5)}, ${lng.toFixed(5)})`);
        state.selectedJunctionDetail = res.junction_group;
        showSelectedJunctionVisuals(res.junction_group);
        renderJunctionGroupInspector(res.junction_group);
        await fetchViewport();
        await refreshStatus();
        loadOverridesList();
      } else {
        showToast(res.error || '移動中心點失敗', true);
      }
      return;
    }

    // 4b. In select mode, prioritize camera icon, then junction group center/signal, then traffic signal, then TR arc, then road, then junction hull
    if (state.tool === 'select') {
      const camHit = pickCameraFeatureAt(e.point);
      if (camHit) {
        await selectCamera(Number(camHit.properties.camera_id));
        return;
      }
      if ($('chkDiffOverlay') && $('chkDiffOverlay').checked && map.getZoom() >= 14.0) {
        const dpLayers = ['diff-points-circle', 'diff-items-line'].filter((id) => map.getLayer(id));
        if (dpLayers.length) {
          const r = isMobileLayout() ? 14 : 9;
          const dhits = map.queryRenderedFeatures([[e.point.x - r, e.point.y - r], [e.point.x + r, e.point.y + r]], { layers: dpLayers });
          if (dhits.length) {
            const did = Number(dhits[0].properties.diff_id);
            if (did) {
              await openDiffItemFromMap(did);
              return;
            }
          }
        }
      }
      const jgCenterHit = pickJunctionCenterAt(e.point);
      if (jgCenterHit) {
        await selectJunctionGroup(Number(jgCenterHit.properties.junction_id));
        return;
      }
      const sigHit = pickSignalFeatureAt(e.point);
      if (sigHit) {
        const sp = sigHit.properties || {};
        const plid = Number(sp.primary_link_id);
        if (plid) {
          await selectLink(plid);
          showToast(`🚦 紅綠燈路口：${sp.road_names || `節點 #${sp.node_id}`}（共 ${sp.signal_count || 1} 方向有號誌）`);
          return;
        }
      }
      const trHit = pickTRFeatureAt(e.point);
      if (trHit) {
        const p = trHit.properties;
        const kindLabel = p.is_timed ? '⏰ 限時段禁轉' : '🔴 全天 24/7 禁轉';
        const ok = confirm(
          `禁轉規則 #${p.restriction_id}（${kindLabel}）\n路徑：${p.from_name} → ${p.to_name} (${p.link_path})\n適用車種：${p.vehicles}\n適用星期：${formatDaysZh(p.days)}\n生效時段：${p.time_windows_text}\n來源：${p.source}\n\n確定要「刪除」這條禁轉規則嗎？`
        );
        if (ok) {
          const res = await apiPost('/api/turn_restriction/delete', { restriction_id: Number(p.restriction_id) });
          if (res.ok) {
            showToast(`已刪除禁轉 #${p.restriction_id} (${p.from_name} → ${p.to_name})`);
            await fetchViewport();
            await refreshStatus();
            loadOverridesList();
            if (state.selectedLinkId != null) selectLink(state.selectedLinkId);
          } else {
            showToast(res.error || '刪除失敗', true);
          }
        }
        return;
      }
    }

    const hit = pickRoadFeatureAt(e.point);
    if (!hit) {
      if (state.tool === 'select') {
        const hullHit = pickJunctionHullAt(e.point);
        if (hullHit) {
          await selectJunctionGroup(Number(hullHit.properties.junction_id));
          return;
        }
      }
      return;
    }
    const lid = Number(hit.properties.link_id);
    const hitRoadName = roadDisplayName(hit.properties.name, hit.properties.route_ref, lid);

    // 5. Quick Flip Oneway
    if (state.tool === 'flip_oneway') {
      const res = await apiPost('/api/link/flip_oneway', { link_id: lid, mode: 'cycle' });
      if (res.ok) {
        const rName = roadDisplayName(res.link.name, res.link.route_ref, lid);
        showToast(`${rName} (#${lid}) 通行方向已改為：${onewayLabelZh(res.link.oneway)}`);
        state.selectedLinkId = lid;
        state.selectedLinkDetail = res.link;
        showSelectedLinkVisuals(res.link);
        renderInspector(res.link);
        await fetchViewport();
        await refreshStatus();
        loadOverridesList();
      } else {
        showToast(res.error || '變更失敗', true);
      }
      return;
    }

    // 6. Split Link
    if (state.tool === 'split') {
      const res = await apiPost('/api/link/split', { link_id: lid, lon: lng, lat });
      if (res.ok) {
        showToast(`已分割 ${hitRoadName} (#${lid}) → #${res.link_a} 與 #${res.link_b}（節點 #${res.mid_node_id}）`);
        await fetchViewport();
        await refreshStatus();
        loadOverridesList();
        await selectLink(res.link_a);
      } else {
        showToast(res.error || '分割失敗', true);
      }
      return;
    }

    // 7. Turn Restriction Pick (Smart 2-Click Resolution or Manual Chain)
    if (state.tool === 'turn_restriction') {
      if (state.trSmartMode) {
        if (!state.trFromLink || (state.trFromLink && state.trToLink)) {
          resetTRState();
          state.trFromLink = { link_id: lid, name: hitRoadName, geometry: hit.geometry };
          state.trChainIds = [lid];
          state.trChainFeatures = [{
            type: 'Feature',
            geometry: hit.geometry,
            properties: { link_id: lid, name: hitRoadName },
          }];
          updateTRChainOverlay();
          renderToolPanel();
          showToast(`已選起點：${hitRoadName} #${lid}，請點選目標路段`);
          return;
        }
        if (state.trFromLink.link_id === lid) return;
        state.trToLink = { link_id: lid, name: hitRoadName, geometry: hit.geometry };
        state.trResolving = true;
        renderToolPanel();
        try {
          const res = await apiPost('/api/tr/resolve_path', {
            from_link_id: state.trFromLink.link_id,
            to_link_id: lid,
          });
          state.trResolving = false;
          state.trResolveInfo = res;
          if (!res.ok) {
            state.trSignedPath = [];
            state.trCandidates = [];
            state.trSelectedCandIdx = null;
            state.trChainIds = [state.trFromLink.link_id, lid];
            state.trChainFeatures = [
              { type: 'Feature', geometry: state.trFromLink.geometry, properties: { link_id: state.trFromLink.link_id, name: state.trFromLink.name } },
              { type: 'Feature', geometry: hit.geometry, properties: { link_id: lid, name: hitRoadName } },
            ];
            updateTRChainOverlay();
            renderToolPanel();
            showToast(res.error || '找不到合法連通路徑', true);
            return;
          }
          state.trCandidates = res.candidates || [];
          if (res.status === 'resolved' && state.trCandidates.length) {
            applyTRCandidate(state.trCandidates[0], 0);
            const bc = res.bridge_link_count || 0;
            const bm = res.bridge_length_m || 0;
            showToast(bc > 0 ? `✓ 已自動補齊 ${bc} 段內部短段（共 ${bm}m）` : `✓ 兩路段直接相連，可直接儲存`);
            if (isMobileLayout()) setSheetState('half', `已補齊 ${state.trChainIds.length} 段禁轉路徑`);
          } else if (res.status === 'ambiguous') {
            state.trSignedPath = [];
            state.trSelectedCandIdx = null;
            state.trChainIds = [state.trFromLink.link_id, lid];
            state.trChainFeatures = [
              { type: 'Feature', geometry: state.trFromLink.geometry, properties: { link_id: state.trFromLink.link_id, name: state.trFromLink.name } },
              { type: 'Feature', geometry: hit.geometry, properties: { link_id: lid, name: hitRoadName } },
            ];
            updateTRChainOverlay();
            renderToolPanel();
            showToast(`偵測到 ${state.trCandidates.length} 條候選路徑，請在右側清單點選確認`);
            if (isMobileLayout()) setSheetState('half', `請從 ${state.trCandidates.length} 條候選路徑選擇`);
          }
        } catch (err) {
          state.trResolving = false;
          state.trResolveInfo = { ok: false, error: err.message };
          renderToolPanel();
          showToast(`路徑解析失敗：${err.message}`, true);
        }
        return;
      }

      // Manual chain mode
      if (state.trChainIds.length && state.trChainIds[state.trChainIds.length - 1] === lid) return;
      state.trSignedPath = [];
      state.trResolveInfo = null;
      state.trCandidates = [];
      state.trChainIds.push(lid);
      state.trChainFeatures.push({
        type: 'Feature',
        geometry: hit.geometry,
        properties: { link_id: lid, name: hitRoadName },
      });
      updateTRChainOverlay();
      renderToolPanel();
      if (isMobileLayout() && state.trChainIds.length >= 2) setSheetState('half', `已選 ${state.trChainIds.length} 段禁轉路徑`);
      return;
    }

    // 8. Select / Edit Geom / Two-stage
    if (state.tool === 'edit_geom') {
      if (state.selectedLinkId === lid) {
        return;
      }
      if (state.selectedLinkId != null && state.editDirty) {
        const ok = confirm('目前路段有尚未儲存的拉線修改，確定要放棄修改並切換至另一條路段嗎？');
        if (!ok) return;
      }
    }
    await selectLink(lid);
    if (state.tool === 'edit_geom' && state.selectedLinkDetail) {
      beginGeometryEdit(state.selectedLinkDetail);
    }
  });

  function laneCombinedArrows(laneObj) {
    const set = new Set();
    for (const t of (laneObj && laneObj.targets) || []) {
      for (const ch of String(t.arrows || '').toUpperCase()) {
        if ('LSRU'.includes(ch)) set.add(ch);
      }
    }
    return 'LSRU'.split('').filter((ch) => set.has(ch)).join('') || 'S';
  }

  function unpackLanesToEditor(detail) {
    const lanes = (detail && detail.lanes) || [];
    const oneway = String((detail && detail.oneway) || 'both');
    const byDir = { fwd: [], bwd: [] };
    for (const ln of lanes) {
      const dir = ln.direction === 'bwd' ? 'bwd' : 'fwd';
      byDir[dir].push(ln);
    }

    const buildDirLanes = (rows) => {
      if (!rows.length) return [];
      let maxLane = 0;
      for (const ln of rows) {
        const fl = Math.max(1, Number(ln.first_lane || 1));
        const segs = String(ln.lane_arrows || 'S').toUpperCase().split('|').map((s) => s.trim()).filter(Boolean);
        const cnt = Math.max(1, Number(ln.lane_count || 1), segs.length);
        if (fl + cnt - 1 > maxLane) maxLane = fl + cnt - 1;
      }
      const physical = Array.from({ length: maxLane }, () => ({ targets: [] }));
      for (const ln of rows) {
        const fl = Math.max(1, Number(ln.first_lane || 1));
        const segs = String(ln.lane_arrows || 'S').toUpperCase().split('|').map((s) => s.trim()).filter(Boolean);
        const cnt = Math.max(1, Number(ln.lane_count || 1), segs.length);
        const rawTo = String(ln.to_link_ids || '').trim();
        for (let k = 0; k < cnt; k++) {
          const laneIdx = fl + k - 1;
          const rawSeg = segs[Math.min(k, segs.length - 1)] || 'S';
          const cleanArrows = 'LSRU'.split('').filter((ch) => rawSeg.includes(ch)).join('') || 'S';
          const bucket = physical[laneIdx].targets;
          const existing = bucket.find((t) => t.to_link_ids === rawTo);
          if (existing) {
            existing.arrows = 'LSRU'.split('').filter((ch) => existing.arrows.includes(ch) || cleanArrows.includes(ch)).join('');
          } else {
            bucket.push({ arrows: cleanArrows, to_link_ids: rawTo });
          }
        }
      }
      // Ensure every physical lane has at least one target entry so no empty hole exists
      for (const pl of physical) {
        if (!pl.targets.length) pl.targets.push({ arrows: 'S', to_link_ids: '' });
      }
      return physical;
    };

    const fwd = buildDirLanes(byDir.fwd);
    const bwd = buildDirLanes(byDir.bwd);
    let activeDir = 'fwd';
    if (oneway === 'bwd' || (oneway === 'both' && !fwd.length && bwd.length)) {
      activeDir = 'bwd';
    }
    return { activeDir, fwd, bwd };
  }

  function packEditorToLanes(editor) {
    const out = [];
    const packDir = (physicalLanes) => {
      // Collect per-target lane mappings in order of first appearance
      const targetOrder = [];
      const targetMap = new Map(); // to_link_ids -> Map(laneNum -> arrows)
      physicalLanes.forEach((pl, idx) => {
        const laneNum = idx + 1;
        for (const t of (pl.targets || [])) {
          const toId = String(t.to_link_ids || '').trim();
          const cleanArrows = 'LSRU'.split('').filter((ch) => String(t.arrows || '').toUpperCase().includes(ch)).join('');
          if (!cleanArrows) continue;
          if (!targetMap.has(toId)) {
            targetMap.set(toId, new Map());
            targetOrder.push(toId);
          }
          const m = targetMap.get(toId);
          const prev = m.get(laneNum) || '';
          m.set(laneNum, 'LSRU'.split('').filter((ch) => prev.includes(ch) || cleanArrows.includes(ch)).join(''));
        }
      });

      for (const toId of targetOrder) {
        const m = targetMap.get(toId);
        const nums = Array.from(m.keys()).sort((a, b) => a - b);
        let i = 0;
        while (i < nums.length) {
          const firstLane = nums[i];
          const segs = [m.get(firstLane)];
          let j = i + 1;
          while (j < nums.length && nums[j] === nums[j - 1] + 1) {
            segs.push(m.get(nums[j]));
            j += 1;
          }
          out.push({
            first_lane: firstLane,
            lane_count: segs.length,
            lane_arrows: segs.join('|'),
            to_link_ids: toId,
          });
          i = j;
        }
      }
    };
    packDir((editor && editor.fwd) || []);
    packDir((editor && editor.bwd) || []);
    return out;
  }

  async function selectLink(linkId) {
    try {
      const detail = await apiGet(`/api/link/${linkId}`);
      if (detail.error) return;
      state.selectedCameraId = null;
      state.selectedCameraDetail = null;
      state.selectedJunctionId = null;
      state.selectedJunctionDetail = null;
      clearSelectedJunctionVisuals();
      clearCameraDraftMarkers();
      if (map.getSource('selected-camera')) map.getSource('selected-camera').setData(emptyFC());

      state.selectedLinkId = linkId;
      state.selectedLinkDetail = detail;
      state.laneEditor = unpackLanesToEditor(detail);
      showSelectedLinkVisuals(detail);
      switchTab('inspector');
      renderInspector(detail);
      if (state.tool === 'two_stage') renderToolPanel();
      if (isMobileLayout()) {
        setSheetState('half', `${roadDisplayName(detail.name, detail.route_ref, detail.link_id)} #${detail.link_id}`);
      }
    } catch (e) {
      showToast(`讀取路段失敗：${e.message}`, true);
    }
  }

  async function selectCamera(cameraId) {
    try {
      const cam = await apiGet(`/api/camera/${cameraId}`);
      if (cam.error) return;
      state.selectedLinkId = null;
      state.selectedLinkDetail = null;
      state.selectedJunctionId = null;
      state.selectedJunctionDetail = null;
      clearSelectedJunctionVisuals();
      clearSelectedLinkVisuals();

      state.selectedCameraId = cameraId;
      state.selectedCameraDetail = cam;
      clearCameraDraftMarkers();
      map.getSource('selected-camera').setData({
        type: 'FeatureCollection',
        features: [{ type: 'Feature', geometry: { type: 'Point', coordinates: [cam.lon, cam.lat] }, properties: { camera_id: cameraId } }],
      });
      switchTab('inspector');
      renderCameraInspector(cam);
      if (isMobileLayout()) {
        const spdTxt = cam.speed_limit_kmh ? ` ${cam.speed_limit_kmh}km/h` : '';
        setSheetState('half', `📷 測速 #${cam.camera_id} ${cam.road_name || ''}${spdTxt}`);
      }
    } catch (e) {
      showToast(`讀取測速失敗：${e.message}`, true);
    }
  }

  async function selectJunctionGroup(junctionId) {
    try {
      const jg = await apiGet(`/api/junction_group/${junctionId}`);
      if (jg.error) return;
      state.selectedLinkId = null;
      state.selectedLinkDetail = null;
      clearSelectedLinkVisuals();
      state.selectedCameraId = null;
      state.selectedCameraDetail = null;
      clearCameraDraftMarkers();
      if (map.getSource('selected-camera')) map.getSource('selected-camera').setData(emptyFC());

      state.selectedJunctionId = jg.junction_id;
      state.selectedJunctionDetail = jg;
      state.jgRelocateMode = false;
      showSelectedJunctionVisuals(jg);
      switchTab('inspector');
      renderJunctionGroupInspector(jg);
      if (isMobileLayout()) {
        setSheetState('half', `💠 複合路口 #${jg.junction_id} ${jg.name || ''}`);
      }
    } catch (e) {
      showToast(`讀取複合路口失敗：${e.message}`, true);
    }
  }

  function renderJunctionGroupInspector(jg) {
    const hasSig = Number(jg.has_signal) === 1;
    const srcLabel = jg.source === 'auto_cluster' ? '自動聚類' : (jg.source === 'manual_edit' ? '手動編輯' : esc(jg.source));
    const relocateBanner = state.jgRelocateMode
      ? '<div class="jg-relocate-banner">📍 請在地圖上直接點擊新的號誌中心點位置（按 Esc 取消）</div>'
      : '';
    const intLinksHtml = (jg.internal_links || []).length
      ? jg.internal_links.map((l) => `
          <div class="list-item" style="padding:6px 8px;margin-bottom:5px;">
            <div class="list-item-top" style="margin-bottom:2px;">
              <a href="#" class="jump-link" data-lid="${l.link_id}" style="color:#7dd3fc;font-weight:600;">${esc(l.name)} #${l.link_id}</a>
              <span class="tag">${l.length_m}m · ${esc(onewayLabelZh(l.oneway))}</span>
            </div>
            <div class="muted">${esc(l.road_form)} · 節點 #${l.from_node} → #${l.to_node}</div>
          </div>`).join('')
      : '<div class="muted">無內部短段</div>';

    const appLinksHtml = (jg.approach_links || []).length
      ? jg.approach_links.slice(0, 16).map((l) => `
          <div class="list-item" style="padding:5px 8px;margin-bottom:4px;">
            <div class="list-item-top" style="margin-bottom:0;">
              <a href="#" class="jump-link" data-lid="${l.link_id}" style="color:#7dd3fc;">${esc(l.name)} #${l.link_id}</a>
              <span>
                <span class="tag ${l.approach_signal ? 'tag-green' : ''}">${l.approach_signal ? '🚦 有號誌' : '無號誌'}</span>
                <span class="tag">${l.can_enter ? '可進場' : '離場'}</span>
              </span>
            </div>
          </div>`).join('')
      : '<div class="muted">無邊界進場路段</div>';

    $('inspectorBody').innerHTML = `
      <div class="card">
        <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:8px;margin-bottom:8px;">
          <div>
            <div class="road-title-main">💠 ${esc(jg.name || `複合路口 #${jg.junction_id}`)}</div>
            <div style="margin-top:4px;display:flex;gap:5px;flex-wrap:wrap;">
              <span class="tag tag-purple">#${jg.junction_id}</span>
              <span class="tag tag-blue">${(jg.node_ids || []).length} 節點</span>
              <span class="tag">${(jg.internal_link_ids || []).length} 內部短段</span>
              <span class="tag">${srcLabel}</span>
            </div>
          </div>
        </div>

        ${relocateBanner}

        <div class="jg-signal-banner ${hasSig ? 'on' : ''}">
          <div>
            <div style="font-weight:700;font-size:13px;">${hasSig ? '🚦 統一紅綠燈：已開啟' : '⚫ 統一紅綠燈：已關閉'}</div>
            <div class="muted">切換時將雙向同步更新所有邊界進場路段號誌（支援 Ctrl+Z）</div>
          </div>
          <button id="btnToggleJgSignal" class="btn ${hasSig ? 'btn-danger' : 'btn-success'} btn-sm">
            ${hasSig ? '關閉號誌' : '開啟號誌'}
          </button>
        </div>

        <div class="form-row">
          <label>複合路口名稱</label>
          <input id="jgNameInput" type="text" value="${esc(jg.name)}" placeholder="例：錦和路 × 連城路" />
        </div>
        <div class="form-grid">
          <div class="form-row"><label>中心經度 (center_lon)</label><input id="jgCenterLon" type="number" step="0.000001" value="${Number(jg.center_lon).toFixed(6)}" /></div>
          <div class="form-row"><label>中心緯度 (center_lat)</label><input id="jgCenterLat" type="number" step="0.000001" value="${Number(jg.center_lat).toFixed(6)}" /></div>
        </div>
        <div class="form-row"><label>修改備註</label><input id="jgNoteInput" type="text" placeholder="選填" /></div>

        <div class="btn-row">
          <button id="btnSaveJgMeta" class="btn btn-primary">儲存名稱／中心點</button>
          <button id="btnRelocateJgCenter" class="btn btn-amber btn-sm">${state.jgRelocateMode ? '取消重設中心' : '📍 重設號誌中心點'}</button>
          <button id="btnUngroupJg" class="btn btn-danger btn-sm">💥 解散複合路口</button>
        </div>
      </div>

      <div class="card">
        <h4>🔗 內部短段 (${(jg.internal_links || []).length})</h4>
        ${intLinksHtml}
      </div>

      <div class="card">
        <h4>🚦 邊界進場路段 (${(jg.approach_links || []).length})</h4>
        ${appLinksHtml}
      </div>

      <div class="card">
        <h4>⚪ 成員節點 (${(jg.nodes || []).length})</h4>
        <div class="muted" style="line-height:1.8;">${(jg.nodes || []).map((n) => `<span class="tag">#${n.node_id}</span>`).join(' ') || '無'}</div>
      </div>`;

    $('btnToggleJgSignal').onclick = async () => {
      const nextSig = hasSig ? 0 : 1;
      const res = await apiPost('/api/junction_group/update', {
        junction_id: jg.junction_id,
        has_signal: nextSig,
        note: ($('jgNoteInput') && $('jgNoteInput').value.trim()) || `複合路口 #${jg.junction_id} 統一號誌改為 ${nextSig ? '開啟' : '關閉'}`,
      });
      if (res.ok) {
        showToast(`複合路口 #${jg.junction_id} 紅綠燈已${nextSig ? '開啟' : '關閉'}（同步更新 ${res.modified_links_count || 0} 條路段）`);
        state.selectedJunctionDetail = res.junction_group;
        showSelectedJunctionVisuals(res.junction_group);
        renderJunctionGroupInspector(res.junction_group);
        await fetchViewport();
        await refreshStatus();
        loadOverridesList();
      } else {
        showToast(res.error || '更新號誌失敗', true);
      }
    };

    $('btnSaveJgMeta').onclick = async () => {
      const res = await apiPost('/api/junction_group/update', {
        junction_id: jg.junction_id,
        name: $('jgNameInput').value.trim(),
        center_lon: Number($('jgCenterLon').value),
        center_lat: Number($('jgCenterLat').value),
        note: $('jgNoteInput').value.trim(),
      });
      if (res.ok) {
        showToast(`已儲存複合路口 #${jg.junction_id} 修改`);
        state.selectedJunctionDetail = res.junction_group;
        showSelectedJunctionVisuals(res.junction_group);
        renderJunctionGroupInspector(res.junction_group);
        await fetchViewport();
        await refreshStatus();
        loadOverridesList();
      } else {
        showToast(res.error || '更新複合路口失敗', true);
      }
    };

    $('btnRelocateJgCenter').onclick = () => {
      if (state.tool !== 'select') setTool('select');
      state.jgRelocateMode = !state.jgRelocateMode;
      map.getCanvas().style.cursor = state.jgRelocateMode ? 'crosshair' : '';
      $('toolHint').textContent = state.jgRelocateMode
        ? `📍 重設複合路口 #${jg.junction_id} 號誌中心點：請直接點擊地圖上的新位置（按 Esc 取消）`
        : TOOL_HINTS.select;
      renderJunctionGroupInspector(jg);
      if (state.jgRelocateMode && isMobileLayout()) {
        setSheetState('collapsed', '點擊地圖放置新中心點');
      }
    };

    $('btnUngroupJg').onclick = async () => {
      if (!confirm(`確定要解散複合路口「${jg.name || `#${jg.junction_id}`}」嗎？\n解散後將恢復個別節點號誌顯示（可用 Ctrl+Z 復原）。`)) return;
      const res = await apiPost('/api/junction_group/ungroup', {
        junction_id: jg.junction_id,
        note: ($('jgNoteInput') && $('jgNoteInput').value.trim()) || '',
      });
      if (res.ok) {
        showToast(`已解散複合路口 #${jg.junction_id}`);
        state.selectedJunctionId = null;
        state.selectedJunctionDetail = null;
        clearSelectedJunctionVisuals();
        $('inspectorBody').innerHTML = '<div class="card"><p class="muted">複合路口已解散。點擊地圖其他要素繼續編輯。</p></div>';
        await fetchViewport();
        await refreshStatus();
        loadOverridesList();
      } else {
        showToast(res.error || '解散失敗', true);
      }
    };

    document.querySelectorAll('#inspectorBody .jump-link').forEach((a) => {
      a.onclick = (ev) => {
        ev.preventDefault();
        selectLink(Number(a.dataset.lid));
      };
    });
  }

  function beginNewCameraDraft(prefill) {
    clearCameraDraftMarkers();
    state.newCamDraft = {
      lon: Number(prefill.lon),
      lat: Number(prefill.lat),
      camera_type: prefill.camera_type || 'fixed_speed',
      speed_limit_kmh: prefill.speed_limit_kmh != null ? Number(prefill.speed_limit_kmh) : 50,
      road_name: prefill.road_name || '',
      heading_deg: prefill.heading_deg != null ? prefill.heading_deg : '',
      enforcement_label: prefill.enforcement_label || '',
      enforcement_tags: prefill.enforcement_tags || '',
      link_id: prefill.link_id || '',
      note: prefill.note || '',
    };
    const el = document.createElement('div');
    el.className = 'report-pin';
    el.textContent = '📷';
    const mk = new maplibregl.Marker({ element: el, draggable: true })
      .setLngLat([state.newCamDraft.lon, state.newCamDraft.lat])
      .addTo(map);
    mk.on('dragend', () => {
      const ll = mk.getLngLat();
      state.newCamDraft.lon = Number(ll.lng.toFixed(6));
      state.newCamDraft.lat = Number(ll.lat.toFixed(6));
      const lonIn = $('ncLon');
      const latIn = $('ncLat');
      if (lonIn) lonIn.value = state.newCamDraft.lon;
      if (latIn) latIn.value = state.newCamDraft.lat;
    });
    state.newCamMarker = mk;
    renderToolPanel();
    if (isMobileLayout()) {
      setSheetState('half', `📷 新增測速 (${state.newCamDraft.lat.toFixed(4)}, ${state.newCamDraft.lon.toFixed(4)})`);
    }
  }

  // ---------------------------------------------------------------------------
  // Geometry Edit (Drag + Midpoint Insert + Touch-Friendly Vertex Selection/Delete)
  // ---------------------------------------------------------------------------
  function coordDistMeters(a, b) {
    if (!a || !b) return 0;
    const cosLat = Math.cos((((a[1] + b[1]) * 0.5) * Math.PI) / 180);
    return Math.hypot((b[0] - a[0]) * 111320 * cosLat, (b[1] - a[1]) * 111132);
  }

  function setSnapTargetPreview(snap) {
    if (!map.getSource('snap-target')) return;
    if (!snap) {
      map.getSource('snap-target').setData(emptyFC());
      return;
    }
    map.getSource('snap-target').setData({
      type: 'FeatureCollection',
      features: [{ type: 'Feature', geometry: { type: 'Point', coordinates: [snap.lon, snap.lat] }, properties: { node_id: snap.node_id } }],
    });
  }

  function syncSelectedEndMarkersFromEdit() {
    if (!state.editCoords || state.editCoords.length < 2) return;
    if (state.selectedEndMarkerA) state.selectedEndMarkerA.setLngLat(state.editCoords[0]);
    if (state.selectedEndMarkerB) state.selectedEndMarkerB.setLngLat(state.editCoords[state.editCoords.length - 1]);
  }

  function beginGeometryEdit(detail) {
    clearDraftMarkers();
    state.editCoords = detail.coords.map((c) => [c[0], c[1]]);
    state.editSnapStart = null;
    state.editSnapEnd = null;
    state.editDirty = false;
    state.selectedVertexIdx = null;
    syncSelectedEndMarkersFromEdit();
    renderGeometryHandles();
    renderToolPanel();
  }

  function deleteSelectedVertex() {
    const idx = state.selectedVertexIdx;
    if (idx == null || idx <= 0 || idx >= state.editCoords.length - 1 || state.editCoords.length <= 2) return;
    state.editCoords.splice(idx, 1);
    state.editDirty = true;
    state.selectedVertexIdx = null;
    renderGeometryHandles();
    renderToolPanel();
    showToast('已刪除頂點');
  }

  function renderGeometryHandles() {
    const prevSel = state.selectedVertexIdx;
    clearDraftMarkers();
    state.selectedVertexIdx = (prevSel != null && prevSel > 0 && prevSel < state.editCoords.length - 1) ? prevSel : null;
    const coords = state.editCoords;
    if (coords.length < 2) return;
    map.getSource('draft-line').setData({
      type: 'FeatureCollection',
      features: [{ type: 'Feature', geometry: { type: 'LineString', coordinates: coords }, properties: {} }],
    });
    syncSelectedEndMarkersFromEdit();

    const detail = state.selectedLinkDetail || {};
    const fromNid = detail.from_node != null ? Number(detail.from_node) : null;
    const toNid = detail.to_node != null ? Number(detail.to_node) : null;

    for (let i = 0; i < coords.length - 1; i++) {
      // Skip midpoint handle if consecutive vertices are visually too close (< 28px) so it never blocks grabbing endpoints
      const p1 = map.project(coords[i]);
      const p2 = map.project(coords[i + 1]);
      if (Math.hypot(p2.x - p1.x, p2.y - p1.y) < 28) continue;

      const mid = [(coords[i][0] + coords[i + 1][0]) / 2, (coords[i][1] + coords[i + 1][1]) / 2];
      const el = document.createElement('div');
      el.className = 'mid-marker';
      el.title = '點擊插入新頂點';
      el.addEventListener('click', (ev) => {
        ev.stopPropagation();
        state.editCoords.splice(i + 1, 0, mid);
        state.editDirty = true;
        state.selectedVertexIdx = i + 1;
        renderGeometryHandles();
        renderToolPanel();
      });
      const mk = new maplibregl.Marker({ element: el }).setLngLat(mid).addTo(map);
      state.vertexMarkers.push(mk);
    }

    coords.forEach((pt, idx) => {
      const isStart = idx === 0;
      const isEnd = idx === coords.length - 1;
      const isEp = isStart || isEnd;
      const isSel = state.selectedVertexIdx === idx;
      const isSnappedOther = (isStart && state.editSnapStart != null) || (isEnd && state.editSnapEnd != null);
      const selfNid = isStart ? fromNid : (isEnd ? toNid : null);
      const otherNid = isStart ? toNid : (isEnd ? fromNid : null);

      const el = document.createElement('div');
      el.className = `vtx-marker${isEp ? ' endpoint' : ''}${isSnappedOther ? ' snapped' : ''}${isSel ? ' selected' : ''}`;
      el.title = isEp
        ? `拖曳${isStart ? '起點 A' : '終點 B'}（靠近鄰近節點自動吸附；按住 Alt 可自由移動不吸附）`
        : '拖曳調整；點擊選取、長按或右鍵刪除此頂點';

      el.addEventListener('click', (ev) => {
        ev.stopPropagation();
        if (!isEp) {
          state.selectedVertexIdx = (state.selectedVertexIdx === idx) ? null : idx;
          renderGeometryHandles();
          renderToolPanel();
        }
      });

      el.addEventListener('contextmenu', (ev) => {
        ev.preventDefault();
        ev.stopPropagation();
        if (!isEp && state.editCoords.length > 2) {
          state.editCoords.splice(idx, 1);
          state.editDirty = true;
          state.selectedVertexIdx = null;
          renderGeometryHandles();
          renderToolPanel();
        }
      });

      // Touch long-press delete (~550ms) for mobile vertex deletion
      let lpTimer = null;
      el.addEventListener('touchstart', () => {
        if (isEp || state.editCoords.length <= 2) return;
        lpTimer = setTimeout(() => {
          state.editCoords.splice(idx, 1);
          state.editDirty = true;
          state.selectedVertexIdx = null;
          renderGeometryHandles();
          renderToolPanel();
          showToast('已長按刪除頂點');
        }, 550);
      }, { passive: true });
      const cancelLp = () => { if (lpTimer) { clearTimeout(lpTimer); lpTimer = null; } };
      el.addEventListener('touchmove', cancelLp, { passive: true });
      el.addEventListener('touchend', cancelLp, { passive: true });

      const mk = new maplibregl.Marker({ element: el, draggable: true }).setLngLat(pt).addTo(map);
      mk.on('dragstart', () => {
        cancelLp();
        state.isDraggingVertex = true;
        map.dragPan.disable();
        const hud = $('hoverHud');
        if (hud) hud.classList.add('hidden');
      });
      mk.on('drag', () => {
        cancelLp();
        const ll = mk.getLngLat();
        let curPt = [ll.lng, ll.lat];
        const hud = $('hoverHud');
        if (isEp) {
          const canSnap = state.editSnapEnabled && !state.altPressed;
          const snap = canSnap
            ? findSnapNodeForEndpoint(ll.lng, ll.lat, {
                excludeNodeIds: otherNid != null ? [otherNid] : [],
                originalNodeId: selfNid,
                maxPx: 16,
                maxMeters: 12,
                origMaxPx: 10,
              })
            : null;
          if (snap) {
            curPt = [snap.lon, snap.lat];
            setSnapTargetPreview(snap);
            if (hud && !isMobileLayout()) {
              hud.textContent = (snap.node_id === selfNid)
                ? `🧲 貼回原節點 #${snap.node_id}`
                : `🧲 放開吸附至節點 #${snap.node_id}（將改接至此路口）`;
              hud.classList.remove('hidden');
            }
          } else {
            setSnapTargetPreview(null);
            if (hud && !isMobileLayout()) {
              const deg = isStart ? Number(detail.from_node_degree || 1) : Number(detail.to_node_degree || 1);
              hud.textContent = deg > 1
                ? (state.editMoveMode === 'move_node'
                    ? `📍 放開將連動移動路口 #${selfNid}（共 ${deg} 條路）｜按住 Alt 停用吸附`
                    : `✂️ 放開將分離為新端點（不影響相鄰路段）`)
                : `📍 自由移動端點（靠近節點自動吸附；按住 Alt 停用吸附）`;
              hud.classList.remove('hidden');
            }
          }
        }
        state.editCoords[idx] = curPt;
        map.getSource('draft-line').setData({
          type: 'FeatureCollection',
          features: [{ type: 'Feature', geometry: { type: 'LineString', coordinates: state.editCoords }, properties: {} }],
        });
        syncSelectedEndMarkersFromEdit();
      });
      mk.on('dragend', () => {
        state.isDraggingVertex = false;
        state.lastVertexDragEndTs = performance.now();
        map.dragPan.enable();
        setSnapTargetPreview(null);
        const hud = $('hoverHud');
        if (hud) hud.classList.add('hidden');

        const ll = mk.getLngLat();
        if (isEp) {
          const canSnap = state.editSnapEnabled && !state.altPressed;
          const snap = canSnap
            ? findSnapNodeForEndpoint(ll.lng, ll.lat, {
                excludeNodeIds: otherNid != null ? [otherNid] : [],
                originalNodeId: selfNid,
                maxPx: 16,
                maxMeters: 12,
                origMaxPx: 10,
              })
            : null;
          if (snap) {
            state.editCoords[idx] = [snap.lon, snap.lat];
            if (snap.node_id === selfNid) {
              if (isStart) state.editSnapStart = null;
              else state.editSnapEnd = null;
              showToast(`端點已貼回原節點 #${snap.node_id}`);
            } else {
              if (isStart) state.editSnapStart = snap.node_id;
              else state.editSnapEnd = snap.node_id;
              showToast(`端點已吸附至節點 #${snap.node_id}（按「儲存幾何修改」生效）`);
            }
          } else {
            state.editCoords[idx] = [ll.lng, ll.lat];
            if (isStart) state.editSnapStart = null;
            else state.editSnapEnd = null;
          }
        } else {
          state.editCoords[idx] = [ll.lng, ll.lat];
        }
        state.editDirty = true;
        // Defer handle rebuild to next macrotask so mouseup/click event cycle completes cleanly
        setTimeout(() => {
          if (state.tool === 'edit_geom' && state.selectedLinkDetail) {
            renderGeometryHandles();
            renderToolPanel();
          }
        }, 0);
      });
      state.vertexMarkers.push(mk);
    });
  }

  // ---------------------------------------------------------------------------
  // Draw New Road Draft & TR Chain
  // ---------------------------------------------------------------------------
  function renderDrawRoadDraft() {
    clearDraftMarkers();
    if (state.drawCoords.length >= 2) {
      map.getSource('draft-line').setData({
        type: 'FeatureCollection',
        features: [{ type: 'Feature', geometry: { type: 'LineString', coordinates: state.drawCoords }, properties: {} }],
      });
    }
    state.drawCoords.forEach((pt, idx) => {
      const el = document.createElement('div');
      el.className = (idx === 0 || idx === state.drawCoords.length - 1) ? 'vtx-marker endpoint' : 'vtx-marker';
      const mk = new maplibregl.Marker({ element: el }).setLngLat(pt).addTo(map);
      state.vertexMarkers.push(mk);
    });
  }

  function updateTRChainOverlay() {
    const feats = state.trChainFeatures.map((f, i) => ({
      ...f,
      properties: {
        ...f.properties,
        role: i === 0 ? 'from' : (i === state.trChainFeatures.length - 1 ? 'to' : 'via'),
      },
    }));
    map.getSource('tr-chain').setData({ type: 'FeatureCollection', features: feats });
  }

  function getMergeSelectionSummary() {
    const selSet = new Set(state.mergeNodeIds);
    const nodeCoords = new Map();
    for (const nf of state.nodesIndex || []) {
      const nid = Number(nf.properties.node_id);
      if (selSet.has(nid)) nodeCoords.set(nid, nf.geometry.coordinates);
    }
    const vLinks = (state.viewportData && state.viewportData.links && state.viewportData.links.features) || [];
    const connectedByNode = new Map();
    const internalLinks = [];
    for (const nid of state.mergeNodeIds) connectedByNode.set(nid, []);
    for (const lf of vLinks) {
      const p = lf.properties || {};
      const u = Number(p.from_node);
      const v = Number(p.to_node);
      const rnm = roadDisplayName(p.name, p.route_ref, p.link_id);
      if (selSet.has(u) && !nodeCoords.has(u) && lf.geometry.coordinates.length) {
        nodeCoords.set(u, lf.geometry.coordinates[0]);
      }
      if (selSet.has(v) && !nodeCoords.has(v) && lf.geometry.coordinates.length) {
        nodeCoords.set(v, lf.geometry.coordinates[lf.geometry.coordinates.length - 1]);
      }
      if (selSet.has(u)) connectedByNode.get(u).push(rnm);
      if (selSet.has(v)) connectedByNode.get(v).push(rnm);
      if (selSet.has(u) && selSet.has(v)) {
        internalLinks.push({
          link_id: Number(p.link_id),
          name: rnm,
          length_m: Number(p.length_m || 0),
          feature: lf,
        });
      }
    }
    let maxDistM = 0;
    const pts = state.mergeNodeIds.map((id) => nodeCoords.get(id)).filter(Boolean);
    if (pts.length >= 2) {
      const cosLat = Math.cos((pts[0][1] * Math.PI) / 180);
      for (let i = 0; i < pts.length; i++) {
        for (let j = i + 1; j < pts.length; j++) {
          const d = Math.hypot((pts[j][0] - pts[i][0]) * 111320 * cosLat, (pts[j][1] - pts[i][1]) * 111132);
          if (d > maxDistM) maxDistM = d;
        }
      }
    }
    return { nodeCoords, connectedByNode, internalLinks, maxDistM };
  }

  function updateMergeNodesOverlay() {
    if (!map.getSource('merge-nodes-sel')) return;
    const { nodeCoords, internalLinks } = getMergeSelectionSummary();
    const nodeFeats = state.mergeNodeIds
      .filter((nid) => nodeCoords.has(nid))
      .map((nid, idx) => ({
        type: 'Feature',
        geometry: { type: 'Point', coordinates: nodeCoords.get(nid) },
        properties: { node_id: nid, order: idx + 1 },
      }));
    map.getSource('merge-nodes-sel').setData({ type: 'FeatureCollection', features: nodeFeats });
    map.getSource('merge-links-preview').setData({
      type: 'FeatureCollection',
      features: internalLinks.map((x) => x.feature),
    });
  }

  function getJGDraftSummary() {
    const selSet = new Set(state.jgDraftNodeIds);
    const nodeCoords = new Map();
    for (const nf of state.nodesIndex || []) {
      const nid = Number(nf.properties.node_id);
      if (selSet.has(nid)) nodeCoords.set(nid, nf.geometry.coordinates);
    }
    const vLinks = (state.viewportData && state.viewportData.links && state.viewportData.links.features) || [];
    const connectedByNode = new Map();
    const internalLinks = [];
    for (const nid of state.jgDraftNodeIds) connectedByNode.set(nid, []);
    for (const lf of vLinks) {
      const p = lf.properties || {};
      const u = Number(p.from_node);
      const v = Number(p.to_node);
      const rnm = roadDisplayName(p.name, p.route_ref, p.link_id);
      if (selSet.has(u) && !nodeCoords.has(u) && lf.geometry.coordinates.length) {
        nodeCoords.set(u, lf.geometry.coordinates[0]);
      }
      if (selSet.has(v) && !nodeCoords.has(v) && lf.geometry.coordinates.length) {
        nodeCoords.set(v, lf.geometry.coordinates[lf.geometry.coordinates.length - 1]);
      }
      if (selSet.has(u)) connectedByNode.get(u).push(rnm);
      if (selSet.has(v)) connectedByNode.get(v).push(rnm);
      if (selSet.has(u) && selSet.has(v) && p.oneway !== 'closed' && !Number(p.is_elevated) && !Number(p.is_tunnel) && !Number(p.is_ramp)) {
        internalLinks.push({
          link_id: Number(p.link_id),
          name: rnm,
          length_m: Number(p.length_m || 0),
          feature: lf,
        });
      }
    }
    let maxDistM = 0;
    const pts = state.jgDraftNodeIds.map((id) => nodeCoords.get(id)).filter(Boolean);
    if (pts.length >= 2) {
      const cosLat = Math.cos((pts[0][1] * Math.PI) / 180);
      for (let i = 0; i < pts.length; i++) {
        for (let j = i + 1; j < pts.length; j++) {
          const d = Math.hypot((pts[j][0] - pts[i][0]) * 111320 * cosLat, (pts[j][1] - pts[i][1]) * 111132);
          if (d > maxDistM) maxDistM = d;
        }
      }
    }
    return { nodeCoords, connectedByNode, internalLinks, maxDistM };
  }

  function updateJGDraftOverlay() {
    if (!map.getSource('jg-selected-nodes')) return;
    const { nodeCoords, internalLinks } = getJGDraftSummary();
    const nodeFeats = state.jgDraftNodeIds
      .filter((nid) => nodeCoords.has(nid))
      .map((nid, idx) => ({
        type: 'Feature',
        geometry: { type: 'Point', coordinates: nodeCoords.get(nid) },
        properties: { node_id: nid, order: idx + 1 },
      }));
    map.getSource('jg-selected-nodes').setData({ type: 'FeatureCollection', features: nodeFeats });
    map.getSource('jg-selected-links').setData({
      type: 'FeatureCollection',
      features: internalLinks.map((x) => x.feature),
    });
  }

  // ---------------------------------------------------------------------------
  // Dedicated Tool Panel Renderer
  // ---------------------------------------------------------------------------
  function renderToolPanel() {
    const box = $('toolPanel');

    if (state.tool === 'camera') {
      const d = state.newCamDraft;
      if (!d) {
        box.innerHTML = `
          <div class="card">
            <h4>📷 測速／科技執法編輯工具</h4>
            <p class="muted">點擊地圖上任意位置即可新增測速／科技執法點（自動吸附最近路段與行向），或點擊既有測速圖示檢視／修改／刪除。</p>
          </div>`;
        return;
      }
      box.innerHTML = `
        <div class="card">
          <h4>📷 新增測速／科技執法 <span class="tag tag-amber">可拖曳圖釘微調</span></h4>
          <div class="form-grid">
            <div class="form-row"><label>緯度 (lat)</label><input id="ncLat" type="number" step="0.000001" value="${d.lat.toFixed(6)}" /></div>
            <div class="form-row"><label>經度 (lon)</label><input id="ncLon" type="number" step="0.000001" value="${d.lon.toFixed(6)}" /></div>
            <div class="form-row"><label>類型</label>
              <select id="ncType">${CAMERA_TYPES.map(([v, l]) => `<option value="${v}" ${v === d.camera_type ? 'selected' : ''}>${l}</option>`).join('')}</select>
            </div>
            <div class="form-row"><label>速限 (km/h，科技執法可填 0)</label><input id="ncSpeed" type="number" min="0" max="130" value="${d.speed_limit_kmh}" /></div>
            <div class="form-row"><label>路名（留空自動吸附）</label><input id="ncRoad" type="text" value="${esc(d.road_name)}" placeholder="自動帶入路段名稱" /></div>
            <div class="form-row"><label>行向角度 (0–360，留空自動)</label><input id="ncHeading" type="number" step="1" value="${esc(d.heading_deg)}" placeholder="自動計算" /></div>
          </div>
          <div class="form-row"><label>科技執法項目說明 (enforcement_label)</label><input id="ncLabel" type="text" value="${esc(d.enforcement_label)}" placeholder="例：闖紅燈、未禮讓行人" /></div>
          <div class="form-row"><label>備註</label><input id="ncNote" type="text" value="${esc(d.note)}" placeholder="選填" /></div>
          <div class="btn-row">
            <button id="btnAddCamCommit" class="btn btn-success">建立測速點</button>
            <button id="btnCancelCamDraft" class="btn btn-secondary">取消</button>
          </div>
        </div>`;

      $('btnCancelCamDraft').onclick = () => {
        state.newCamDraft = null;
        clearCameraDraftMarkers();
        renderToolPanel();
      };
      $('btnAddCamCommit').onclick = async () => {
        const res = await apiPost('/api/camera/add', {
          lat: Number($('ncLat').value),
          lon: Number($('ncLon').value),
          camera_type: $('ncType').value,
          speed_limit_kmh: Number($('ncSpeed').value) || 0,
          road_name: $('ncRoad').value.trim(),
          heading_deg: $('ncHeading').value.trim() === '' ? null : Number($('ncHeading').value),
          enforcement_label: $('ncLabel').value.trim(),
          link_id: d.link_id ? Number(d.link_id) : 0,
          note: $('ncNote').value.trim(),
        });
        if (res.ok) {
          showToast(`已新增測速點 #${res.camera_id}`);
          state.newCamDraft = null;
          clearCameraDraftMarkers();
          renderToolPanel();
          await fetchViewport();
          await refreshStatus();
          loadOverridesList();
          await selectCamera(res.camera_id);
        } else {
          showToast(res.error || '新增測速失敗', true);
        }
      };
      return;
    }

    if (state.tool === 'edit_geom') {
      if (!state.selectedLinkDetail) {
        box.innerHTML = `<div class="card"><h4>📐 拉線／幾何編輯</h4><p class="muted">請先點擊地圖上任一條道路以顯示可拖曳的頂點控制點。</p></div>`;
        return;
      }
      const d = state.selectedLinkDetail;
      const rLabel = roadDisplayName(d.name, d.route_ref, d.link_id);
      const canDelVtx = state.selectedVertexIdx != null && state.selectedVertexIdx > 0 && state.selectedVertexIdx < state.editCoords.length - 1;
      const origA = d.coords && d.coords.length ? d.coords[0] : null;
      const origB = d.coords && d.coords.length ? d.coords[d.coords.length - 1] : null;
      const movedAFree = state.editSnapStart == null && origA && state.editCoords.length >= 2 && coordDistMeters(origA, state.editCoords[0]) > 0.1;
      const movedBFree = state.editSnapEnd == null && origB && state.editCoords.length >= 2 && coordDistMeters(origB, state.editCoords[state.editCoords.length - 1]) > 0.1;
      const sharedMoved = (movedAFree && Number(d.from_node_degree || 1) > 1) || (movedBFree && Number(d.to_node_degree || 1) > 1);

      const epTags = [];
      if (state.editSnapStart != null) {
        epTags.push(`<span class="tag tag-green">🧲 A 端點 → 改接至節點 #${state.editSnapStart}</span>`);
      } else if (movedAFree) {
        const deg = Number(d.from_node_degree || 1);
        epTags.push(`<span class="tag tag-amber">📍 A 端點已移動${deg > 1 ? `（共用路口・${deg} 路）` : ''}</span>`);
      }
      if (state.editSnapEnd != null) {
        epTags.push(`<span class="tag tag-green">🧲 B 端點 → 改接至節點 #${state.editSnapEnd}</span>`);
      } else if (movedBFree) {
        const deg = Number(d.to_node_degree || 1);
        epTags.push(`<span class="tag tag-amber">📍 B 端點已移動${deg > 1 ? `（共用路口・${deg} 路）` : ''}</span>`);
      }

      const sharedModeHtml = sharedMoved ? `
        <div class="form-row" style="margin:6px 0 8px; padding:7px 8px; background:rgba(251,191,36,0.1); border:1px solid rgba(251,191,36,0.35); border-radius:6px;">
          <label style="color:#fde047; font-weight:700; margin-bottom:4px;">共用路口端點移動方式</label>
          <label class="check-box" style="margin-bottom:4px;"><input type="radio" name="geomMoveMode" value="move_node" ${state.editMoveMode === 'move_node' ? 'checked' : ''} />連動移動整個路口節點（相鄰道路跟著移）</label>
          <label class="check-box"><input type="radio" name="geomMoveMode" value="detach" ${state.editMoveMode === 'detach' ? 'checked' : ''} />僅分離此路段端點（建立新節點）</label>
        </div>` : '';

      box.innerHTML = `
        <div class="card">
          <h4>📐 ${esc(rLabel)} <span class="tag tag-amber">#${d.link_id} · ${state.editCoords.length} 頂點</span>${state.editDirty ? ' <span class="tag tag-blue">未儲存</span>' : ''}</h4>
          <p class="muted">拖曳黃色端點可改接至鄰近路口（16px 內精準吸附）或移動路口位置；拖曳白點改彎度、點藍點加點、右鍵刪點。</p>
          ${epTags.length ? `<div style="display:flex;flex-wrap:wrap;gap:4px;margin-bottom:6px;">${epTags.join('')}</div>` : ''}
          <label class="check-box" style="margin-bottom:6px;"><input id="chkGeomAutoSnap" type="checkbox" ${state.editSnapEnabled ? 'checked' : ''} />自動吸附鄰近路口節點（拖曳時按住 Alt 可暫停）</label>
          ${sharedModeHtml}
          <div class="btn-row">
            <button id="btnSaveGeom" class="btn btn-success">💾 儲存幾何修改</button>
            <button id="btnDelSelectedVtx" class="btn btn-danger btn-sm" ${canDelVtx ? '' : 'disabled'}>🗑️ 刪除選中頂點${canDelVtx ? ` (#${state.selectedVertexIdx})` : ''}</button>
            <button id="btnCancelGeom" class="btn btn-secondary btn-sm">重置</button>
          </div>
        </div>`;
      $('chkGeomAutoSnap').onchange = (ev) => {
        state.editSnapEnabled = !!ev.target.checked;
      };
      box.querySelectorAll('input[name="geomMoveMode"]').forEach((rb) => {
        rb.onchange = () => {
          if (rb.checked) state.editMoveMode = rb.value;
        };
      });
      $('btnDelSelectedVtx').onclick = () => deleteSelectedVertex();
      $('btnSaveGeom').onclick = async () => {
        const res = await apiPost('/api/link/geometry', {
          link_id: state.selectedLinkDetail.link_id,
          coords: state.editCoords,
          snap_start_node: state.editSnapStart,
          snap_end_node: state.editSnapEnd,
          endpoint_move_mode: state.editMoveMode,
        });
        if (res.ok) {
          const rn = roadDisplayName(res.link.name, res.link.route_ref, res.link.link_id);
          const extra = res.moved_incident_count > 0
            ? `（已連動更新 ${res.moved_incident_count} 條相鄰道路）`
            : (res.detached_nodes && res.detached_nodes.length ? `（已分離建立新節點 #${res.detached_nodes.join(', #')}）` : '');
          showToast(`已儲存 ${rn} (#${res.link.link_id}) 新幾何（長度 ${res.link.length_m}m）${extra}`);
          state.selectedLinkDetail = res.link;
          showSelectedLinkVisuals(res.link);
          beginGeometryEdit(res.link);
          renderInspector(res.link);
          await fetchViewport();
          await refreshStatus();
          loadOverridesList();
        } else {
          showToast(res.error || '儲存幾何失敗', true);
        }
      };
      $('btnCancelGeom').onclick = () => beginGeometryEdit(state.selectedLinkDetail);
      return;
    }

    if (state.tool === 'draw_road') {
      box.innerHTML = `
        <div class="card">
          <h4>✏️ 繪製新道路 / 匝道 <span class="tag tag-blue">已點 ${state.drawCoords.length} 點</span></h4>
          <p class="muted">在地圖上依序點擊路徑，端點 12m 內會自動吸附至既有路口節點或自動分割既有道路接通。</p>
          <div class="form-grid">
            <div class="form-row"><label>路名</label><input id="drName" type="text" placeholder="例：新開匝道" /></div>
            <div class="form-row"><label>編號</label><input id="drRef" type="text" placeholder="例：台64" /></div>
            <div class="form-row"><label>道路等級</label><select id="drClass">${ROAD_CLASSES.map(([v, l]) => `<option value="${v}" ${v === 'local' ? 'selected' : ''}>${l}</option>`).join('')}</select></div>
            <div class="form-row"><label>道路型態</label><select id="drForm">${ROAD_FORMS.map(([v, l]) => `<option value="${v}">${l}</option>`).join('')}</select></div>
            <div class="form-row"><label>單行道</label>
              <select id="drOneway">
                <option value="both">雙向 (both)</option>
                <option value="forward">正向單行 (起→終)</option>
                <option value="backward">反向單行 (終→起)</option>
              </select>
            </div>
            <div class="form-row"><label>速限 (km/h)</label><input id="drSpeed" type="number" value="40" min="10" max="120" /></div>
          </div>
          <div class="check-grid">
            <label class="check-box"><input id="drCar" type="checkbox" checked />汽車</label>
            <label class="check-box"><input id="drBig" type="checkbox" checked />重機</label>
            <label class="check-box"><input id="drScooter" type="checkbox" checked />白牌</label>
            <label class="check-box"><input id="drElev" type="checkbox" />高架</label>
            <label class="check-box"><input id="drTun" type="checkbox" />隧道</label>
            <label class="check-box"><input id="drRamp" type="checkbox" />匝道</label>
          </div>
          <label class="check-box" style="margin-bottom:8px;"><input id="drAutoSplit" type="checkbox" checked />端點貼近既有道路時自動切開接通 (T字路口)</label>
          <div class="btn-row">
            <button id="btnCommitRoad" class="btn btn-success" ${state.drawCoords.length < 2 ? 'disabled' : ''}>建立新道路</button>
            <button id="btnPopRoadPt" class="btn btn-secondary" ${state.drawCoords.length === 0 ? 'disabled' : ''}>退回一點</button>
            <button id="btnClearRoad" class="btn btn-danger" ${state.drawCoords.length === 0 ? 'disabled' : ''}>清除重畫</button>
          </div>
        </div>`;
      $('btnPopRoadPt').onclick = () => { state.drawCoords.pop(); renderDrawRoadDraft(); renderToolPanel(); };
      $('btnClearRoad').onclick = () => { state.drawCoords = []; renderDrawRoadDraft(); renderToolPanel(); };
      $('btnCommitRoad').onclick = async () => {
        const spd = Number($('drSpeed').value) || 40;
        const res = await apiPost('/api/link/add', {
          coords: state.drawCoords,
          auto_split_on_snap: $('drAutoSplit').checked,
          props: {
            name: $('drName').value.trim(),
            route_ref: $('drRef').value.trim(),
            road_class: $('drClass').value,
            road_form: $('drForm').value,
            oneway: $('drOneway').value,
            speed_fwd_kmh: spd,
            speed_bwd_kmh: spd,
            allow_car: $('drCar').checked ? 1 : 0,
            allow_bigbike: $('drBig').checked ? 1 : 0,
            allow_scooter: $('drScooter').checked ? 1 : 0,
            is_elevated: $('drElev').checked ? 1 : 0,
            is_tunnel: $('drTun').checked ? 1 : 0,
            is_ramp: $('drRamp').checked ? 1 : 0,
          },
        });
        if (res.ok) {
          showToast(`已建立新路段 #${res.link_id}（起點:${res.snapped.start} / 終點:${res.snapped.end}）`);
          state.drawCoords = [];
          clearDraftMarkers();
          renderToolPanel();
          await fetchViewport();
          await refreshStatus();
          loadOverridesList();
          await selectLink(res.link_id);
        } else {
          showToast(res.error || '建立道路失敗', true);
        }
      };
      return;
    }

    if (state.tool === 'turn_restriction') {
      const smart = state.trSmartMode;
      const ri = state.trResolveInfo;
      const canSubmit = smart
        ? (state.trSignedPath.length >= 2 && state.trSignedPath.length <= 8)
        : (state.trChainIds.length >= 2 && state.trChainIds.length <= 8);

      const chainHtml = state.trChainFeatures.length
        ? state.trChainFeatures.map((f, i) => {
            const roleCls = i === 0 ? 'tag-blue' : (i === state.trChainFeatures.length - 1 ? 'tag-red' : 'tag-amber');
            const signTok = state.trSignedPath[i] ? ` (${state.trSignedPath[i]})` : ` #${f.properties.link_id}`;
            return `<span class="tag ${roleCls}">${esc(f.properties.name)}${esc(signTok)}</span>`;
          }).join(' → ')
        : `<span class="muted">${smart ? '請點擊地圖上的「起點路段」，再直接點擊「目標路段」自動智慧補齊中間短段。' : '手動模式：依序點擊每一條相連路段（進入路段 → 目標路段）。'}</span>`;

      let smartStatusHtml = '';
      if (smart) {
        if (state.trResolving) {
          smartStatusHtml = '<div class="tr-status-box warn">⏳ 正在搜尋符合單行道方向的最短路徑...</div>';
        } else if (ri && ri.ok && ri.status === 'resolved') {
          const bc = ri.bridge_link_count || 0;
          const bm = ri.bridge_length_m || 0;
          const jgNote = ri.junction_id ? ` · 複合路口 #${ri.junction_id}` : '';
          smartStatusHtml = `<div class="tr-status-box">✓ ${bc > 0 ? `已自動補齊 <b>${bc}</b> 段內部短段，共 <b>${bm}m</b>` : '兩路段直接相連（無需橋接）'}${jgNote}，可直接按「新增此禁轉」！</div>`;
        } else if (ri && ri.ok && ri.status === 'ambiguous') {
          const candCards = (state.trCandidates || []).map((c, idx) => {
            const isSel = state.trSelectedCandIdx === idx;
            const pathTxt = (c.link_names || []).map((nm, k) => `${nm} (${(c.signed_path || [])[k] || ''})`).join(' → ');
            const intBadge = c.all_internal ? '<span class="tag tag-purple">群組內部</span>' : '';
            return `
              <div class="tr-cand-card ${isSel ? 'selected' : ''}" data-cidx="${idx}">
                <div class="list-item-top" style="margin-bottom:3px;">
                  <span><span class="tag tag-blue">候選 ${idx + 1}</span> ${intBadge}</span>
                  <span class="tag tag-amber">橋接 ${c.bridge_link_count} 段 · ${c.bridge_length_m}m</span>
                </div>
                <div style="font-size:11.5px;line-height:1.5;">${esc(pathTxt)}</div>
              </div>`;
          }).join('');
          smartStatusHtml = `
            <div class="tr-status-box warn">⚠️ 偵測到 ${state.trCandidates.length} 條相近候選路徑，滑過可於地圖預覽、點選確認：</div>
            <div class="tr-cand-list">${candCards}</div>`;
        } else if (ri && !ri.ok) {
          smartStatusHtml = `<div class="tr-status-box err">✗ ${esc(ri.error || '無法補齊路徑')}</div>`;
        }
      }

      box.innerHTML = `
        <div class="card">
          <h4>🚫 新增禁止轉向 (Turn Restriction)</h4>
          <div class="mode-toggle-bar">
            <button type="button" class="mode-pill ${smart ? 'active' : ''}" id="btnTrModeSmart">✨ 兩點智慧補齊</button>
            <button type="button" class="mode-pill ${!smart ? 'active' : ''}" id="btnTrModeManual">🔧 手動逐段加選</button>
          </div>
          ${smartStatusHtml}
          <div style="margin-bottom:8px; line-height:1.8;">${chainHtml}</div>
          <div class="check-grid">
            <label class="check-box"><input id="trCar" type="checkbox" checked />🚗 汽車</label>
            <label class="check-box"><input id="trBig" type="checkbox" checked />🏍️ 重機</label>
            <label class="check-box"><input id="trScooter" type="checkbox" checked />🛵 白牌</label>
          </div>
          <div class="form-row"><label>適用星期</label>
            <select id="trDays">
              <option value="all">每天（週一～週日）</option>
              <option value="mon,tue,wed,thu,fri">平日（週一～週五）</option>
              <option value="sat,sun">假日（週六日）</option>
            </select>
          </div>
          <div class="form-row">
            <label>生效時段（免符號智慧輸入，例：<code>07000900</code>、<code>7-9</code>、<code>07000900 17001900</code>）</label>
            <input id="trTimeWin" type="text" placeholder="留空為全天 24/7；可輸入 07000900 或 7-9, 17-19" autocomplete="off" />
            <div class="preset-chips">
              <button type="button" class="preset-chip tr-tw-preset" data-val="">全天</button>
              <button type="button" class="preset-chip tr-tw-preset" data-val="07:00-09:00">07-09</button>
              <button type="button" class="preset-chip tr-tw-preset" data-val="17:00-19:00">17-19</button>
              <button type="button" class="preset-chip tr-tw-preset" data-val="07:00-09:00, 17:00-19:00">07-09 &amp; 17-19</button>
            </div>
            <div id="trTimePreview" class="tw-preview muted">全天（24 小時生效）</div>
          </div>
          <div class="form-row"><label>備註</label><input id="trNote" type="text" placeholder="例：尖峰禁止左轉" /></div>
          <div class="btn-row">
            <button id="btnAddTR" class="btn btn-danger" ${canSubmit ? '' : 'disabled'}>新增此禁轉</button>
            <button id="btnClearTR" class="btn btn-secondary">清空已選</button>
          </div>
        </div>`;

      $('btnTrModeSmart').onclick = () => {
        if (!state.trSmartMode) {
          state.trSmartMode = true;
          resetTRState();
          renderToolPanel();
        }
      };
      $('btnTrModeManual').onclick = () => {
        if (state.trSmartMode) {
          state.trSmartMode = false;
          state.trSignedPath = [];
          state.trResolveInfo = null;
          state.trCandidates = [];
          state.trSelectedCandIdx = null;
          previewTRCandidate(null);
          renderToolPanel();
        }
      };

      box.querySelectorAll('.tr-cand-card').forEach((card) => {
        const cidx = Number(card.dataset.cidx);
        card.onmouseenter = () => previewTRCandidate(state.trCandidates[cidx]);
        card.onmouseleave = () => previewTRCandidate(null);
        card.onclick = () => {
          applyTRCandidate(state.trCandidates[cidx], cidx);
          showToast(`已選擇候選路徑 ${cidx + 1}（橋接 ${state.trCandidates[cidx].bridge_length_m}m）`);
        };
      });

      const updateTRTimePreview = () => {
        const parsed = parseTimeWindowsInput($('trTimeWin').value);
        const pv = $('trTimePreview');
        if (!parsed.ok) {
          pv.className = 'tw-preview err';
          pv.textContent = `✗ 格式錯誤：${parsed.error}`;
          $('btnAddTR').disabled = true;
        } else if (parsed.isAllDay) {
          pv.className = 'tw-preview muted';
          pv.textContent = '全天（24 小時生效）';
          $('btnAddTR').disabled = !canSubmit;
        } else {
          pv.className = 'tw-preview ok';
          pv.textContent = `✓ 將存為：${parsed.summary}`;
          $('btnAddTR').disabled = !canSubmit;
        }
        return parsed;
      };

      $('trTimeWin').oninput = updateTRTimePreview;
      box.querySelectorAll('.tr-tw-preset').forEach((btn) => {
        btn.onclick = () => {
          $('trTimeWin').value = btn.dataset.val || '';
          updateTRTimePreview();
        };
      });

      $('btnClearTR').onclick = () => {
        resetTRState();
        renderToolPanel();
      };
      $('btnAddTR').onclick = async () => {
        const parsed = updateTRTimePreview();
        if (!parsed.ok) {
          showToast(`時段格式錯誤：${parsed.error}`, true);
          return;
        }
        const payload = {
          link_ids: state.trChainIds,
          rule_type: 'no_turn',
          applies_car: $('trCar').checked ? 1 : 0,
          applies_bigbike: $('trBig').checked ? 1 : 0,
          applies_scooter: $('trScooter').checked ? 1 : 0,
          days: $('trDays').value,
          time_windows: parsed.windows,
          note: $('trNote').value.trim(),
        };
        if (state.trSignedPath && state.trSignedPath.length >= 2) {
          payload.signed_path = state.trSignedPath;
        }
        const res = await apiPost('/api/turn_restriction/add', payload);
        if (res.ok) {
          const pathNames = state.trChainFeatures.map((f) => f.properties.name).join(' → ');
          showToast(`已新增禁轉 #${res.restriction_id}：${pathNames}（${parsed.summary}）`);
          const firstLid = state.trChainIds[0];
          resetTRState();
          renderToolPanel();
          await fetchViewport();
          await refreshStatus();
          loadOverridesList();
          await selectLink(firstLid);
        } else {
          showToast(res.error || '新增禁轉失敗', true);
        }
      };
      return;
    }

    if (state.tool === 'two_stage') {
      const d = state.selectedLinkDetail;
      if (!d) {
        box.innerHTML = `<div class="card"><h4>🟦 白牌兩段式左轉工具</h4><p class="muted">請點擊地圖上任一路段，即可快速開關正向或反向終點的兩段式待轉。</p></div>`;
        return;
      }
      const rName = roadDisplayName(d.name, d.route_ref, d.link_id);
      const hasFwd = d.hooks.some((h) => h.direction === 'forward');
      const hasBwd = d.hooks.some((h) => h.direction === 'backward');
      const fwdTxt = d.fwd_label || `正向（A→B）`;
      const bwdTxt = d.bwd_label || `反向（B→A）`;
      box.innerHTML = `
        <div class="card">
          <h4>🟦 ${esc(rName)} <span class="tag tag-blue">#${d.link_id}</span></h4>
          <div class="dir-banner">
            <div><span class="dir-dot-a">● A 起點</span>（${esc(d.from_cross_name || `#${d.from_node}`)}） → <span class="dir-dot-b">● B 終點</span>（${esc(d.to_cross_name || `#${d.to_node}`)}）</div>
          </div>
          <div class="btn-row" style="flex-direction:column;">
            <button id="btnHookFwd" class="btn ${hasFwd ? 'btn-danger' : 'btn-primary'}">${hasFwd ? '✓ 移除：' : '+ 新增：'}${esc(fwdTxt)} 待轉</button>
            <button id="btnHookBwd" class="btn ${hasBwd ? 'btn-danger' : 'btn-primary'}">${hasBwd ? '✓ 移除：' : '+ 新增：'}${esc(bwdTxt)} 待轉</button>
          </div>
        </div>`;
      $('btnHookFwd').onclick = () => toggleTwoStage(d.link_id, 'forward', !hasFwd);
      $('btnHookBwd').onclick = () => toggleTwoStage(d.link_id, 'backward', !hasBwd);
      return;
    }

    if (state.tool === 'merge_nodes') {
      const { connectedByNode, internalLinks, maxDistM } = getMergeSelectionSummary();
      const tooFar = maxDistM > 80;
      const distBadge = state.mergeNodeIds.length >= 2
        ? `<span class="tag ${tooFar ? 'tag-red' : 'tag-green'}">最大距離 ${maxDistM.toFixed(1)}m${tooFar ? '（超過 80m 上限）' : ''}</span>`
        : '';
      const nodesHtml = state.mergeNodeIds.length
        ? state.mergeNodeIds.map((nid, idx) => {
            const roads = [...new Set(connectedByNode.get(nid) || [])].slice(0, 4).join(' × ') || '（點選於畫面內）';
            return `
              <div class="list-item" style="padding:6px 8px;margin-bottom:5px;">
                <div class="list-item-top" style="margin-bottom:2px;">
                  <span><span class="tag ${idx === 0 ? 'tag-green' : 'tag-amber'}">${idx === 0 ? '保留主點' : `#${idx + 1}`}</span> <b>節點 #${nid}</b></span>
                  <button type="button" class="btn btn-secondary btn-sm btn-rm-mnode" data-nid="${nid}">✕</button>
                </div>
                <div class="muted">${esc(roads)}</div>
              </div>`;
          }).join('')
        : '<div class="muted" style="margin-bottom:8px;">尚未選擇節點。請點擊地圖上的<b>白色路口節點</b>，或直接點擊一條<b>短連接段</b>一次選取兩端點。</div>';

      const internalHtml = internalLinks.length
        ? `<div class="list-item" style="border-color:rgba(244,63,94,0.55);margin-bottom:8px;">
            <div style="font-size:12px;font-weight:700;color:#fda4af;margin-bottom:4px;">將自動消除 ${internalLinks.length} 條內部短段（並遷移關聯禁轉）：</div>
            ${internalLinks.map((x) => `<div class="muted">• ${esc(x.name)} #${x.link_id} (${x.length_m}m)</div>`).join('')}
          </div>`
        : (state.mergeNodeIds.length >= 2 ? '<div class="muted" style="margin-bottom:8px;">所選節點間無內部短段，合併後將直接重連至單一節點。</div>' : '');

      const canMerge = state.mergeNodeIds.length >= 2 && !tooFar;
      box.innerHTML = `
        <div class="card">
          <h4>🔀 合併路口節點 ${distBadge}</h4>
          <p class="muted">可合併複雜路口重複節點、消除微短段並自動遷移禁轉規則（支援 Ctrl+Z 完整復原）。</p>
          ${nodesHtml}
          ${internalHtml}
          <div class="form-row"><label>備註</label><input id="mergeNote" type="text" placeholder="選填（例：合併分離式路口短段）" /></div>
          <div class="btn-row">
            <button id="btnMergeFirst" class="btn btn-primary" ${canMerge ? '' : 'disabled'}>合併至第一點</button>
            <button id="btnMergeCentroid" class="btn btn-purple" ${canMerge ? '' : 'disabled'}>合併至中點</button>
            <button id="btnClearMerge" class="btn btn-secondary btn-sm" ${state.mergeNodeIds.length ? '' : 'disabled'}>清空</button>
          </div>
        </div>`;

      box.querySelectorAll('.btn-rm-mnode').forEach((btn) => {
        btn.onclick = () => {
          const nid = Number(btn.dataset.nid);
          state.mergeNodeIds = state.mergeNodeIds.filter((x) => x !== nid);
          updateMergeNodesOverlay();
          renderToolPanel();
        };
      });
      $('btnClearMerge').onclick = () => {
        clearMergeSelection();
        renderToolPanel();
      };
      const doMerge = async (mode) => {
        if (!canMerge) return;
        const modeTxt = mode === 'centroid' ? '所有節點中點' : `第一點 (#${state.mergeNodeIds[0]})`;
        if (!confirm(`確定要將 ${state.mergeNodeIds.length} 個路口節點合併至${modeTxt}？\n（將消除 ${internalLinks.length} 條內部短段，可用 Ctrl+Z 復原）`)) return;
        try {
          const res = await apiPost('/api/nodes/merge', {
            node_ids: state.mergeNodeIds,
            target_mode: mode,
            note: ($('mergeNote') && $('mergeNote').value.trim()) || '',
          });
          if (res.ok) {
            showToast(`已合併 ${res.merged_count} 節點 → #${res.keep_node_id}（消除 ${res.deleted_links.length} 短段、遷移 ${res.tr_migrated} 禁轉）`);
            clearMergeSelection();
            if (state.selectedLinkId != null && res.deleted_links.includes(state.selectedLinkId)) {
              state.selectedLinkId = null;
              state.selectedLinkDetail = null;
              clearSelectedLinkVisuals();
            }
            renderToolPanel();
            await fetchViewport();
            await refreshStatus();
            loadOverridesList();
          } else {
            showToast(res.error || '合併路口失敗', true);
          }
        } catch (err) {
          showToast(`合併路口錯誤：${err.message}`, true);
        }
      };
      $('btnMergeFirst').onclick = () => doMerge('first');
      $('btnMergeCentroid').onclick = () => doMerge('centroid');
      return;
    }

    if (state.tool === 'junction_group') {
      const { connectedByNode, internalLinks, maxDistM } = getJGDraftSummary();
      const tooFar = maxDistM > 90;
      const distBadge = state.jgDraftNodeIds.length >= 2
        ? `<span class="tag ${tooFar ? 'tag-red' : 'tag-green'}">最大跨距 ${maxDistM.toFixed(1)}m${tooFar ? '（超過 90m 上限）' : ''}</span>`
        : '';
      const nodesHtml = state.jgDraftNodeIds.length
        ? state.jgDraftNodeIds.map((nid) => {
            const roads = [...new Set(connectedByNode.get(nid) || [])].slice(0, 4).join(' × ') || '（已選取）';
            return `
              <div class="list-item" style="padding:5px 8px;margin-bottom:5px;">
                <div class="list-item-top" style="margin-bottom:2px;">
                  <span><span class="tag tag-blue">節點 #${nid}</span></span>
                  <button type="button" class="btn btn-secondary btn-sm btn-rm-jgnode" data-nid="${nid}">✕</button>
                </div>
                <div class="muted">${esc(roads)}</div>
              </div>`;
          }).join('')
        : '<div class="muted" style="margin-bottom:8px;">請點擊地圖上的<b>白色路口節點</b>逐點選取，或直接點擊 <b>1 條內部短段</b>一次選取兩端點。</div>';

      const internalHtml = internalLinks.length
        ? `<div class="list-item" style="border-color:rgba(168,85,247,0.55);margin-bottom:8px;">
            <div style="font-size:12px;font-weight:700;color:#d8b4fe;margin-bottom:4px;">將自動納入 ${internalLinks.length} 條內部短段：</div>
            ${internalLinks.map((x) => `<div class="muted">• ${esc(x.name)} #${x.link_id} (${x.length_m}m)</div>`).join('')}
          </div>`
        : '';

      const canCreate = state.jgDraftNodeIds.length >= 2 && !tooFar;
      box.innerHTML = `
        <div class="card">
          <h4>💠 建立複合路口 ${distBadge}</h4>
          <p class="muted">將分隔島或快慢車道的多個路口節點邏輯歸組，地圖紅綠燈將合一為單一圖示，且導航與兩點智慧禁轉自動辨識內部短段。</p>
          ${nodesHtml}
          ${internalHtml}
          <div class="form-row"><label>複合路口名稱（留空自動組合交叉路名）</label><input id="jgCreateName" type="text" placeholder="例：錦和路 × 連城路" /></div>
          <div class="form-row"><label>號誌設定</label>
            <select id="jgCreateSignal">
              <option value="auto" selected>自動偵測（依成員現有紅綠燈狀態）</option>
              <option value="1">強制開啟統一紅綠燈</option>
              <option value="0">強制關閉統一紅綠燈</option>
            </select>
          </div>
          <label class="check-box" style="margin-bottom:8px;"><input id="jgReplaceExisting" type="checkbox" />若與既有複合路口重疊則直接取代</label>
          <div class="form-row"><label>備註</label><input id="jgCreateNote" type="text" placeholder="選填" /></div>
          <div class="btn-row">
            <button id="btnCreateJG" class="btn btn-purple" ${canCreate ? '' : 'disabled'}>💠 建立複合路口</button>
            <button id="btnClearJG" class="btn btn-secondary btn-sm" ${state.jgDraftNodeIds.length ? '' : 'disabled'}>清空</button>
          </div>
        </div>`;

      box.querySelectorAll('.btn-rm-jgnode').forEach((btn) => {
        btn.onclick = () => {
          const nid = Number(btn.dataset.nid);
          state.jgDraftNodeIds = state.jgDraftNodeIds.filter((x) => x !== nid);
          updateJGDraftOverlay();
          renderToolPanel();
        };
      });
      $('btnClearJG').onclick = () => {
        clearJGDraft();
        renderToolPanel();
      };
      const submitCreateJG = async (replaceFlag) => {
        const sigMode = $('jgCreateSignal').value;
        const payload = {
          node_ids: state.jgDraftNodeIds,
          name: $('jgCreateName').value.trim(),
          note: $('jgCreateNote').value.trim(),
          replace_existing: !!replaceFlag,
        };
        if (sigMode === '1' || sigMode === '0') {
          payload.has_signal = Number(sigMode);
        }
        const res = await apiPost('/api/junction_group/create', payload);
        if (res.ok) {
          showToast(`已建立複合路口 #${res.junction_id}（${res.junction_group.name}）`);
          state.jgDraftNodeIds = [];
          renderToolPanel();
          await fetchViewport();
          await refreshStatus();
          loadOverridesList();
          await selectJunctionGroup(res.junction_id);
        } else if (res.code === 'overlap' && !replaceFlag) {
          const names = (res.conflicts || []).map((c) => `#${c.junction_id} ${c.name}`).join('、');
          if (confirm(`所選節點與既有複合路口（${names}）重疊。\n是否取代既有群組並建立新的複合路口？`)) {
            await submitCreateJG(true);
          }
        } else {
          showToast(res.error || '建立複合路口失敗', true);
        }
      };
      $('btnCreateJG').onclick = () => submitCreateJG($('jgReplaceExisting').checked);
      return;
    }

    if (state.tool === 'route_test') {
      const rv = state.routeVisible;
      let resHtml = '<p class="muted">請在地圖點擊 <b>起點 A</b> 與 <b>終點 B</b>（放置後可直接拖曳 A/B 圖釘即時重算）。</p>';
      if (state.routeLoading) {
        resHtml = '<div class="card" style="text-align:center;color:#7dd3fc;">⏳ 正在計算三車種即時路線...</div>';
      } else if (state.routeResult) {
        if (state.routeResult.error) {
          resHtml = `<div class="list-item" style="border-color:#ef4444;color:#fca5a5;">❌ ${esc(state.routeResult.error)}</div>`;
        } else {
          const labels = [
            ['car', '🚗 汽車 (藍線)'],
            ['bigbike', '🏍️ 大型重機 (橘線)'],
            ['scooter', '🛵 白牌機車 (綠線)'],
          ];
          const trInfo = state.routeResult.active_tr_count != null
            ? ` · 生效禁轉 <b>${state.routeResult.active_tr_count}</b> 筆`
            : '';
          resHtml = `<div class="muted" style="margin-bottom:6px;">子圖 ${state.routeResult.subgraph_links.toLocaleString()} 路段${trInfo} · 耗時 <b>${state.routeResult.elapsed_ms} ms</b></div>` +
            labels.map(([k, title]) => {
              const r = state.routeResult.routes[k];
              const dimStyle = rv[k] ? '' : 'opacity:0.42;';
              if (!r || !r.found) {
                return `<div class="route-card ${k}" style="${dimStyle}"><strong>${title}</strong><div style="color:#fca5a5;margin-top:4px;">無法規劃：${esc(r ? r.reason : '無結果')}</div></div>`;
              }
              const km = (r.distance_m / 1000).toFixed(2);
              const mins = Math.max(1, Math.round(r.duration_sec / 60));
              const hookBadge = r.two_stage_turns && r.two_stage_turns.length
                ? `<div style="margin-top:4px;"><span class="tag tag-blue">🟦 含 ${r.two_stage_turns.length} 處兩段式左轉：${r.two_stage_turns.map((h) => esc(h.road + '→' + h.to_road)).join('、')}</span></div>`
                : '';
              const steps = r.turn_steps || [];
              const stepsDetail = steps.length
                ? `<details style="margin-top:5px;">
                    <summary style="cursor:pointer;font-size:11.5px;color:#7dd3fc;">檢視逐步導航清單 (${steps.length} 步)</summary>
                    <ol class="turn-steps-list">${steps.map((s) => `<li><b>${esc(s.maneuver)}</b> → ${esc(s.road)} <span class="muted">(${s.distance_m}m)</span>${s.is_two_stage ? ' <span class="tag tag-blue">兩段待轉</span>' : ''}</li>`).join('')}</ol>
                  </details>`
                : '';
              return `
                <div class="route-card ${k}" style="${dimStyle}">
                  <div style="display:flex;justify-content:space-between;"><strong>${title}</strong><span><b>${km} km</b> · ${mins} 分</span></div>
                  <div class="muted" style="margin-top:4px;">${r.road_steps.slice(0, 8).map(esc).join(' → ')}${r.road_steps.length > 8 ? ' ...' : ''}</div>
                  ${hookBadge}
                  ${stepsDetail}
                </div>`;
            }).join('');
        }
      }
      box.innerHTML = `
        <div class="card">
          <h4>🧭 三車種即時尋路測試</h4>
          <div class="veh-toggle-bar">
            <button type="button" class="veh-pill ${rv.car ? 'active-car' : ''}" data-veh="car">🚗 汽車</button>
            <button type="button" class="veh-pill ${rv.bigbike ? 'active-bigbike' : ''}" data-veh="bigbike">🏍️ 重機</button>
            <button type="button" class="veh-pill ${rv.scooter ? 'active-scooter' : ''}" data-veh="scooter">🛵 白牌</button>
          </div>
          <div class="preset-chips" style="margin-bottom:8px;">
            <button type="button" class="preset-chip rt-vpreset" data-mode="all">全部對比</button>
            <button type="button" class="preset-chip rt-vpreset" data-mode="car">只看汽車</button>
            <button type="button" class="preset-chip rt-vpreset" data-mode="bigbike">只看重機</button>
            <button type="button" class="preset-chip rt-vpreset" data-mode="scooter">只看白牌</button>
          </div>
          <div class="form-grid">
            <div class="form-row"><label>測試星期</label>
              <select id="rtDay">
                ${[['mon','週一'],['tue','週二'],['wed','週三'],['thu','週四'],['fri','週五'],['sat','週六'],['sun','週日']]
                  .map(([v, l]) => `<option value="${v}" ${v === state.routeDay ? 'selected' : ''}>${l}</option>`).join('')}
              </select>
            </div>
            <div class="form-row"><label>測試時間 (HH:MM)</label><input id="rtTime" type="time" value="${esc(state.routeTime)}" /></div>
          </div>
          <div class="preset-chips" style="margin-bottom:8px;">
            <button type="button" class="preset-chip rt-tpreset" data-preset="now">現在</button>
            <button type="button" class="preset-chip rt-tpreset" data-day="mon" data-time="08:00">平日 08:00 尖峰</button>
            <button type="button" class="preset-chip rt-tpreset" data-day="mon" data-time="18:00">平日 18:00 尖峰</button>
            <button type="button" class="preset-chip rt-tpreset" data-day="sat" data-time="14:00">假日 14:00</button>
          </div>
          <div class="btn-row" style="margin-bottom:8px;">
            <button id="btnRerunRoute" class="btn btn-primary btn-sm" ${!(state.routeA && state.routeB) || state.routeLoading ? 'disabled' : ''}>重新試算</button>
            <button id="btnSwapRoute" class="btn btn-secondary btn-sm" ${!(state.routeA && state.routeB) ? 'disabled' : ''}>⇄ 起終點互換</button>
            <button id="btnFitRoute" class="btn btn-secondary btn-sm" ${!(state.routeA && state.routeB) ? 'disabled' : ''}>📍 縮放至路線</button>
            <button id="btnClearRoute" class="btn btn-secondary btn-sm">清除</button>
          </div>
          ${resHtml}
        </div>`;

      box.querySelectorAll('.veh-pill').forEach((btn) => {
        btn.onclick = () => {
          const v = btn.dataset.veh;
          state.routeVisible[v] = !state.routeVisible[v];
          applyRouteVisibility();
          renderToolPanel();
        };
      });
      box.querySelectorAll('.rt-vpreset').forEach((btn) => {
        btn.onclick = () => {
          const m = btn.dataset.mode;
          if (m === 'all') {
            state.routeVisible = { car: true, bigbike: true, scooter: true };
          } else {
            state.routeVisible = { car: m === 'car', bigbike: m === 'bigbike', scooter: m === 'scooter' };
          }
          applyRouteVisibility();
          renderToolPanel();
        };
      });
      box.querySelectorAll('.rt-tpreset').forEach((btn) => {
        btn.onclick = () => {
          if (btn.dataset.preset === 'now') {
            const now = new Date();
            const days = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
            state.routeDay = days[now.getDay()];
            state.routeTime = `${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}`;
          } else {
            state.routeDay = btn.dataset.day || 'mon';
            state.routeTime = btn.dataset.time || '12:00';
          }
          if (state.routeA && state.routeB) runRouteTest();
          else renderToolPanel();
        };
      });
      $('rtDay').onchange = (e) => { state.routeDay = e.target.value; };
      $('rtTime').onchange = (e) => { state.routeTime = e.target.value; };
      $('btnRerunRoute').onclick = () => runRouteTest();
      $('btnSwapRoute').onclick = () => {
        if (!state.routeA || !state.routeB) return;
        const tmp = state.routeA;
        state.routeA = state.routeB;
        state.routeB = tmp;
        placeRouteMarker('A', state.routeA.lon, state.routeA.lat);
        placeRouteMarker('B', state.routeB.lon, state.routeB.lat);
        runRouteTest();
      };
      $('btnFitRoute').onclick = () => {
        if (!state.routeA || !state.routeB) return;
        const bounds = new maplibregl.LngLatBounds();
        bounds.extend([state.routeA.lon, state.routeA.lat]);
        bounds.extend([state.routeB.lon, state.routeB.lat]);
        if (state.routeResult && state.routeResult.routes) {
          for (const veh of ['car', 'bigbike', 'scooter']) {
            if (!state.routeVisible[veh]) continue;
            const r = state.routeResult.routes[veh];
            if (r && r.found && r.geometry && r.geometry.coordinates) {
              for (const pt of r.geometry.coordinates) bounds.extend(pt);
            }
          }
        }
        map.fitBounds(bounds, { padding: 72, maxZoom: 17, duration: 500 });
      };
      $('btnClearRoute').onclick = () => { clearRoutePins(); renderToolPanel(); };
      return;
    }

    box.innerHTML = '';
  }

  async function runRouteTest() {
    if (!state.routeA || !state.routeB) return;
    state.routeLoading = true;
    renderToolPanel();
    try {
      const res = await apiPost('/api/route', {
        start_lon: state.routeA.lon,
        start_lat: state.routeA.lat,
        end_lon: state.routeB.lon,
        end_lat: state.routeB.lat,
        day: state.routeDay,
        time: state.routeTime,
      });
      state.routeResult = res;
      if (res.routes) {
        for (const veh of ['car', 'bigbike', 'scooter']) {
          const r = res.routes[veh];
          map.getSource(`route-${veh}`).setData(
            r && r.found
              ? { type: 'FeatureCollection', features: [{ type: 'Feature', geometry: r.geometry, properties: { veh } }] }
              : emptyFC()
          );
        }
        applyRouteVisibility();
        showToast(`三車種試算完成（${res.elapsed_ms} ms）`);
      } else if (res.error) {
        showToast(res.error, true);
      }
    } catch (err) {
      state.routeResult = { error: `導航測試請求失敗：${err.message}` };
      showToast(`導航測試失敗：${err.message}`, true);
    } finally {
      state.routeLoading = false;
      renderToolPanel();
      if (isMobileLayout()) setSheetState('half', '三車種即時尋路結果');
    }
  }

  // ---------------------------------------------------------------------------
  // Camera Inspector & Editor
  // ---------------------------------------------------------------------------
  function renderCameraInspector(c) {
    $('inspectorBody').innerHTML = `
      <div class="card">
        <h4>
          <span>📷 測速／科技執法 #${c.camera_id}</span>
          <span class="tag tag-purple">${esc(c.source)}</span>
        </h4>
        <div class="muted" style="margin-bottom:8px;">座標：${c.lat.toFixed(6)}, ${c.lon.toFixed(6)} · 綁定路段：${c.link_id ? `<a href="#" id="camJumpLink" style="color:#7dd3fc;">#${c.link_id}</a>` : '無'}</div>

        <div class="form-grid">
          <div class="form-row"><label>類型 (camera_type)</label>
            <select id="cType">${CAMERA_TYPES.map(([v, l]) => `<option value="${v}" ${v === c.camera_type ? 'selected' : ''}>${l}</option>`).join('')}</select>
          </div>
          <div class="form-row"><label>速限 (km/h，0=無速限)</label><input id="cSpeed" type="number" min="0" max="130" value="${c.speed_limit_kmh}" /></div>
          <div class="form-row"><label>路名 (road_name)</label><input id="cRoad" type="text" value="${esc(c.road_name)}" /></div>
          <div class="form-row"><label>路段方向 (direction)</label>
            <select id="cDir">
              <option value="forward" ${c.direction === 'forward' ? 'selected' : ''}>正向 (forward)</option>
              <option value="backward" ${c.direction === 'backward' ? 'selected' : ''}>反向 (backward)</option>
            </select>
          </div>
          <div class="form-row"><label>行向角度 (heading_deg)</label><input id="cHeading" type="number" step="0.5" min="0" max="360" value="${c.heading_deg}" /></div>
          <div class="form-row"><label>路段 ID (link_id)</label><input id="cLinkId" type="number" value="${c.link_id}" /></div>
          <div class="form-row"><label>區間長度 (m)</label><input id="cSecLen" type="number" min="0" value="${c.section_length_m}" /></div>
          <div class="form-row"><label>配對相機 ID</label><input id="cPaired" type="number" min="0" value="${c.paired_camera_id}" /></div>
          <div class="form-row"><label>緯度 (lat)</label><input id="cLat" type="number" step="0.000001" value="${c.lat.toFixed(6)}" /></div>
          <div class="form-row"><label>經度 (lon)</label><input id="cLon" type="number" step="0.000001" value="${c.lon.toFixed(6)}" /></div>
        </div>
        <div class="form-row"><label>科技執法項目標籤 (enforcement_tags)</label><input id="cTags" type="text" value="${esc(c.enforcement_tags)}" placeholder="例：red_light,pedestrian_yield" /></div>
        <div class="form-row"><label>科技執法中文播報說明 (enforcement_label)</label><input id="cLabel" type="text" value="${esc(c.enforcement_label)}" placeholder="例：闖紅燈、車輛未禮讓行人" /></div>
        <div class="form-row"><label>修改備註</label><input id="cNote" type="text" placeholder="選填" /></div>

        <div class="btn-row">
          <button id="btnSaveCam" class="btn btn-primary">儲存測速修改</button>
          <button id="btnMoveCamPin" class="btn btn-amber btn-sm">📍 拖曳移動位置</button>
          <button id="btnDeleteCam" class="btn btn-danger btn-sm">🗑️ 刪除此測速</button>
        </div>
      </div>`;

    if ($('camJumpLink')) {
      $('camJumpLink').onclick = (ev) => { ev.preventDefault(); selectLink(c.link_id); };
    }

    $('btnMoveCamPin').onclick = () => {
      clearCameraDraftMarkers();
      const el = document.createElement('div');
      el.className = 'report-pin';
      el.textContent = '⇄';
      const mk = new maplibregl.Marker({ element: el, draggable: true })
        .setLngLat([Number($('cLon').value), Number($('cLat').value)])
        .addTo(map);
      mk.on('dragend', () => {
        const ll = mk.getLngLat();
        $('cLon').value = ll.lng.toFixed(6);
        $('cLat').value = ll.lat.toFixed(6);
        showToast('已更新座標草稿，請按「儲存測速修改」寫入');
      });
      state.moveCamMarker = mk;
      showToast('請拖曳地圖上的黃色圖釘，再按「儲存測速修改」');
      if (isMobileLayout()) setSheetState('collapsed', `拖曳圖釘移動測速 #${c.camera_id}`);
    };

    $('btnSaveCam').onclick = async () => {
      const updates = {
        camera_type: $('cType').value,
        speed_limit_kmh: Number($('cSpeed').value) || 0,
        road_name: $('cRoad').value.trim(),
        direction: $('cDir').value,
        heading_deg: Number($('cHeading').value) || 0,
        link_id: Number($('cLinkId').value) || 0,
        section_length_m: Number($('cSecLen').value) || 0,
        paired_camera_id: Number($('cPaired').value) || 0,
        enforcement_tags: $('cTags').value.trim(),
        enforcement_label: $('cLabel').value.trim(),
        lat: Number($('cLat').value),
        lon: Number($('cLon').value),
      };
      const res = await apiPost('/api/camera/update', {
        camera_id: c.camera_id,
        updates,
        note: $('cNote').value.trim(),
      });
      if (res.ok) {
        clearCameraDraftMarkers();
        showToast(`已更新測速點 #${c.camera_id}`);
        state.selectedCameraDetail = res.camera;
        renderCameraInspector(res.camera);
        await fetchViewport();
        await refreshStatus();
        loadOverridesList();
      } else {
        showToast(res.error || '更新測速失敗', true);
      }
    };

    $('btnDeleteCam').onclick = async () => {
      if (!confirm(`確定要刪除測速點 #${c.camera_id} (${c.road_name || c.camera_type}) 嗎？可用復原還原。`)) return;
      const res = await apiPost('/api/camera/delete', { camera_id: c.camera_id, note: $('cNote').value.trim() });
      if (res.ok) {
        clearCameraDraftMarkers();
        state.selectedCameraId = null;
        state.selectedCameraDetail = null;
        if (map.getSource('selected-camera')) map.getSource('selected-camera').setData(emptyFC());
        $('inspectorBody').innerHTML = '<div class="card"><p class="muted">測速點已刪除。點擊其他道路或測速點繼續編輯。</p></div>';
        showToast(`已刪除測速點 #${c.camera_id}`);
        await fetchViewport();
        await refreshStatus();
        loadOverridesList();
      } else {
        showToast(res.error || '刪除測速失敗', true);
      }
    };
  }

  // ---------------------------------------------------------------------------
  // Visual Lane Arrow Editor (Asphalt 2D Road Preview + Left-to-Right Lane Cards)
  // ---------------------------------------------------------------------------
  function arrowsToGlyphs(code) {
    const mapG = { L: '↰', S: '↑', R: '↱', U: '↶' };
    return String(code || '').toUpperCase().split('').map((ch) => mapG[ch] || ch).join('');
  }

  function arrowsToZhText(code) {
    const mapT = { L: '左轉', S: '直行', R: '右轉', U: '迴轉' };
    return String(code || '').toUpperCase().split('').map((ch) => mapT[ch]).filter(Boolean).join('＋') || '直行';
  }

  function renderLaneEditorBlock(d) {
    const container = $('laneEditorMount');
    if (!container) return;

    const ed = state.laneEditor || { activeDir: 'fwd', fwd: [], bwd: [] };
    const oneway = String(d.oneway || 'both');
    if (oneway === 'fwd' && ed.activeDir === 'bwd' && !ed.bwd.length) ed.activeDir = 'fwd';
    if (oneway === 'bwd' && ed.activeDir === 'fwd' && !ed.fwd.length) ed.activeDir = 'bwd';

    const dir = ed.activeDir === 'bwd' ? 'bwd' : 'fwd';
    const lanes = ed[dir] || [];
    const laneCountBadge = $('laneCountBadge');
    if (laneCountBadge) {
      laneCountBadge.textContent = oneway === 'both'
        ? `正 ${ed.fwd.length}道 / 反 ${ed.bwd.length}道`
        : `${lanes.length} 道`;
    }

    const dirHeading = dir === 'fwd'
      ? `行進方向 A→B（${esc(d.fwd_compass || '正向')}${d.to_cross_name ? `・往${esc(d.to_cross_name)}` : ''}）`
      : `行進方向 B→A（${esc(d.bwd_compass || '反向')}${d.from_cross_name ? `・往${esc(d.from_cross_name)}` : ''}）`;

    // 0. Direction switcher tabs (for two-way roads, or when both directions have entries)
    const showDirTabs = (oneway === 'both') || (ed.fwd.length > 0 && ed.bwd.length > 0);
    const dirTabsHtml = showDirTabs
      ? `<div class="lane-dir-tabs">
          <button type="button" class="lane-dir-tab ${dir === 'fwd' ? 'active' : ''}" data-ldir="fwd">
            <span>🟢 正向 A→B（${ed.fwd.length} 車道）</span>
            <span class="ldt-sub">往${esc(d.fwd_compass || '正向')}${d.to_cross_name ? `・朝${esc(d.to_cross_name)}` : ''}</span>
          </button>
          <button type="button" class="lane-dir-tab ${dir === 'bwd' ? 'active' : ''}" data-ldir="bwd">
            <span>🟠 反向 B→A（${ed.bwd.length} 車道）</span>
            <span class="ldt-sub">往${esc(d.bwd_compass || '反向')}${d.from_cross_name ? `・朝${esc(d.from_cross_name)}` : ''}</span>
          </button>
        </div>`
      : '';

    // 1. Realistic Asphalt 2D Preview Strip (shows ONLY actual physical lanes in this direction!)
    const asphaltHtml = lanes.length
      ? `<div class="asphalt-wrap">
          <div class="asphalt-orient"><span>← 最內側（最左）</span><span>${dirHeading}</span><span>最外側（最右）→</span></div>
          <div class="asphalt-preview">
            ${lanes.map((pl, idx) => {
              const comb = laneCombinedArrows(pl);
              return `
                <div class="asphalt-lane" title="第 ${idx + 1} 道：${esc(arrowsToZhText(comb))}">
                  <span class="asphalt-arrows">${esc(arrowsToGlyphs(comb))}</span>
                  <span class="asphalt-lane-num">第 ${idx + 1} 道</span>
                </div>`;
            }).join('')}
          </div>
        </div>`
      : `<div class="muted" style="margin-bottom:8px;">此方向目前未設定車道箭頭。點擊下方「+ 加一車道（在右側）」即可建立。</div>`;

    // Prioritize incident roads matching the active direction's exit node!
    const primaryNode = dir === 'fwd' ? 'to_node' : 'from_node';
    const primaryLabel = dir === 'fwd' ? 'B 終點出口道路（本方向常用）' : 'A 起點出口道路（本方向常用）';
    const secondaryLabel = dir === 'fwd' ? 'A 起點相連道路（對向）' : 'B 終點相連道路（對向）';
    const incList = d.incidents || [];
    const primaryGroup = incList.filter((x) => x.shared_at === primaryNode).sort((a, b) => a.link_id - b.link_id);
    const secondaryGroup = incList.filter((x) => x.shared_at !== primaryNode).sort((a, b) => a.link_id - b.link_id);

    const buildTargetOptions = (currentVal) => {
      const val = String(currentVal || '').trim();
      const opts = ['<option value="">（不指定目標路段）</option>'];
      let matched = !val;
      const fmtInc = (x) => {
        const dirTxt = x.compass ? `（${x.compass}）` : '';
        return `${x.name}${dirTxt} #${x.link_id}`;
      };
      if (primaryGroup.length) {
        opts.push(`<optgroup label="${primaryLabel}">` + primaryGroup.map((x) => {
          const sel = String(x.link_id) === val ? 'selected' : '';
          if (sel) matched = true;
          return `<option value="${x.link_id}" ${sel}>${esc(fmtInc(x))}</option>`;
        }).join('') + `</optgroup>`);
      }
      if (secondaryGroup.length) {
        opts.push(`<optgroup label="${secondaryLabel}">` + secondaryGroup.map((x) => {
          const sel = String(x.link_id) === val ? 'selected' : '';
          if (sel) matched = true;
          return `<option value="${x.link_id}" ${sel}>${esc(fmtInc(x))}</option>`;
        }).join('') + `</optgroup>`);
      }
      if (!matched && val) {
        const firstId = val.split(',')[0].trim();
        const incHit = incList.find((x) => String(x.link_id) === firstId);
        const multiTag = val.includes(',') ? `（多段延伸：${val}）` : `#${val}`;
        const disp = incHit ? `${incHit.name} ${multiTag}` : `目標路段 ${multiTag}`;
        opts.push(`<option value="${esc(val)}" selected>${esc(disp)}</option>`);
      }
      return opts.join('');
    };

    // 2. Left-to-right individual PHYSICAL lane cards
    const cardsHtml = lanes.map((pl, idx) => {
      const comb = laneCombinedArrows(pl);
      const posBadge = lanes.length === 1
        ? '單一車道'
        : (idx === 0 ? '最內側 / 最左' : (idx === lanes.length - 1 ? '最外側 / 最右' : '中間車道'));
      const has = (ch) => comb.includes(ch);
      const targetsHtml = (pl.targets || []).map((t, tidx) => `
        <div class="lane-target-row">
          <span class="lane-target-badge" title="${esc(arrowsToZhText(t.arrows))}">${esc(arrowsToGlyphs(t.arrows))} ${esc(arrowsToZhText(t.arrows))}</span>
          <select class="ln-to-sel" data-lidx="${idx}" data-tidx="${tidx}">
            ${buildTargetOptions(t.to_link_ids)}
          </select>
        </div>`).join('');
      return `
        <div class="lane-card" data-lidx="${idx}">
          <div class="lane-card-header">
            <div class="lane-card-title">
              <span>第 ${idx + 1} 車道</span>
              <span class="tag tag-blue">${posBadge}</span>
              <span class="muted">${esc(arrowsToZhText(comb))}</span>
            </div>
            <button type="button" class="btn btn-danger btn-sm btn-del-lane" data-lidx="${idx}">刪除此道</button>
          </div>
          <div class="arrow-btn-grid">
            <button type="button" class="arrow-toggle-lg ${has('L') ? 'active' : ''}" data-lidx="${idx}" data-arrow="L"><span class="ag-sym">↰</span><span class="ag-txt">左轉</span></button>
            <button type="button" class="arrow-toggle-lg ${has('S') ? 'active' : ''}" data-lidx="${idx}" data-arrow="S"><span class="ag-sym">↑</span><span class="ag-txt">直行</span></button>
            <button type="button" class="arrow-toggle-lg ${has('R') ? 'active' : ''}" data-lidx="${idx}" data-arrow="R"><span class="ag-sym">↱</span><span class="ag-txt">右轉</span></button>
            <button type="button" class="arrow-toggle-lg ${has('U') ? 'active' : ''}" data-lidx="${idx}" data-arrow="U"><span class="ag-sym">↶</span><span class="ag-txt">迴轉</span></button>
          </div>
          <div class="form-row" style="margin-bottom:0;">
            <label>各箭頭對應接往道路（選填，可留空）</label>
            <div class="lane-target-list">${targetsHtml}</div>
          </div>
        </div>`;
    }).join('');

    const packedPreview = packEditorToLanes(ed);
    const rawCodeText = packedPreview.length
      ? packedPreview.map((r) => `first_lane=${r.first_lane}, count=${r.lane_count}, arrows="${r.lane_arrows}"${r.to_link_ids ? `, to=[${r.to_link_ids}]` : ''}`).join('\n')
      : '（空）';

    container.innerHTML = `
      ${dirTabsHtml}
      ${asphaltHtml}
      <div class="lane-cards-flow">${cardsHtml}</div>
      <div class="btn-row" style="margin-top:6px;">
        <button type="button" id="btnAddLaneCard" class="btn btn-secondary btn-sm">+ 加一車道（在右側）</button>
        <button type="button" id="btnSaveLanes" class="btn btn-primary btn-sm">💾 儲存車道箭頭</button>
      </div>
      <details class="meta-details" style="margin-top:8px;">
        <summary>進階原始代碼檢視（雙向共 ${packedPreview.length} 筆連線）</summary>
        <pre class="log-console" style="height:auto;max-height:110px;margin-top:6px;">${esc(rawCodeText)}</pre>
      </details>`;

    container.querySelectorAll('.lane-dir-tab').forEach((btn) => {
      btn.onclick = () => {
        state.laneEditor.activeDir = btn.dataset.ldir;
        renderLaneEditorBlock(d);
      };
    });

    container.querySelectorAll('.arrow-toggle-lg').forEach((btn) => {
      btn.onclick = () => {
        const idx = Number(btn.dataset.lidx);
        const ch = btn.dataset.arrow;
        const pl = state.laneEditor[dir][idx];
        const comb = laneCombinedArrows(pl);
        if (comb.includes(ch)) {
          if (comb.length <= 1) {
            showToast('每個車道至少需保留一個方向箭頭', true);
            return;
          }
          pl.targets = pl.targets
            .map((t) => ({ ...t, arrows: t.arrows.replace(ch, '') }))
            .filter((t) => t.arrows.length > 0);
        } else {
          // If only a single untargeted entry exists, combine onto it; otherwise add a dedicated target row for this arrow
          if (pl.targets.length === 1 && !pl.targets[0].to_link_ids) {
            pl.targets[0].arrows = 'LSRU'.split('').filter((k) => pl.targets[0].arrows.includes(k) || k === ch).join('');
          } else {
            pl.targets.push({ arrows: ch, to_link_ids: '' });
          }
        }
        renderLaneEditorBlock(d);
      };
    });

    container.querySelectorAll('.ln-to-sel').forEach((sel) => {
      sel.onchange = () => {
        const lidx = Number(sel.dataset.lidx);
        const tidx = Number(sel.dataset.tidx);
        const pl = state.laneEditor[dir][lidx];
        if (pl && pl.targets[tidx]) {
          pl.targets[tidx].to_link_ids = sel.value;
          // Merge duplicate rows pointing to the exact same non-empty target
          const merged = [];
          for (const t of pl.targets) {
            const hit = t.to_link_ids ? merged.find((m) => m.to_link_ids === t.to_link_ids) : null;
            if (hit) {
              hit.arrows = 'LSRU'.split('').filter((k) => hit.arrows.includes(k) || t.arrows.includes(k)).join('');
            } else {
              merged.push({ ...t });
            }
          }
          pl.targets = merged;
        }
        renderLaneEditorBlock(d);
      };
    });

    container.querySelectorAll('.btn-del-lane').forEach((btn) => {
      btn.onclick = () => {
        state.laneEditor[dir].splice(Number(btn.dataset.lidx), 1);
        renderLaneEditorBlock(d);
      };
    });

    $('btnAddLaneCard').onclick = () => {
      state.laneEditor[dir].push({ targets: [{ arrows: 'S', to_link_ids: '' }] });
      renderLaneEditorBlock(d);
    };

    $('btnSaveLanes').onclick = async () => {
      const payloadLanes = packEditorToLanes(state.laneEditor);
      const res = await apiPost('/api/link/lanes', {
        link_id: d.link_id,
        lanes: payloadLanes,
        note: ($('fNote') && $('fNote').value.trim()) || '',
      });
      if (res.ok) {
        const rName = roadDisplayName(d.name, d.route_ref, d.link_id);
        showToast(`已儲存 ${rName} (#${d.link_id}) 車道箭頭配置`);
        const keepDir = state.laneEditor.activeDir;
        state.selectedLinkDetail = res.link;
        state.laneEditor = unpackLanesToEditor(res.link);
        state.laneEditor.activeDir = keepDir;
        renderLaneEditorBlock(res.link);
        await refreshStatus();
        loadOverridesList();
      } else {
        showToast(res.error || '儲存車道失敗', true);
      }
    };
  }

  // ---------------------------------------------------------------------------
  // Link Inspector Panel
  // ---------------------------------------------------------------------------
  async function toggleTwoStage(linkId, direction, enabled) {
    const res = await apiPost('/api/two_stage/set', { link_id: linkId, direction, enabled });
    if (res.ok) {
      const rName = roadDisplayName(res.link.name, res.link.route_ref, linkId);
      const dirTxt = direction === 'forward' ? (res.link.fwd_label || '正向') : (res.link.bwd_label || '反向');
      showToast(`${enabled ? '已新增' : '已移除'} ${rName} (#${linkId}) ${dirTxt} 兩段式待轉`);
      state.selectedLinkDetail = res.link;
      renderInspector(res.link);
      if (state.tool === 'two_stage') renderToolPanel();
      await fetchViewport();
      await refreshStatus();
      loadOverridesList();
    } else {
      showToast(res.error || '待轉更新失敗', true);
    }
  }

  function renderInspector(d) {
    const rTitle = d.name || d.route_ref || '(無路名路段)';
    const hasFwdHook = d.hooks.some((h) => h.direction === 'forward');
    const hasBwdHook = d.hooks.some((h) => h.direction === 'backward');
    const fwdCompass = d.fwd_compass || '正向';
    const bwdCompass = d.bwd_compass || '反向';
    const fwdCross = d.to_cross_name ? `・朝${d.to_cross_name}` : '';
    const bwdCross = d.from_cross_name ? `・朝${d.from_cross_name}` : '';
    const fwdLabel = d.fwd_label || `正向（${fwdCompass}${fwdCross}，A→B）`;
    const bwdLabel = d.bwd_label || `反向（${bwdCompass}${bwdCross}，B→A）`;
    const sigFwdText = d.to_cross_name ? `A→B 終點紅綠燈（朝${d.to_cross_name}）` : `A→B 終點紅綠燈（${fwdCompass}）`;
    const sigBwdText = d.from_cross_name ? `B→A 終點紅綠燈（朝${d.from_cross_name}）` : `B→A 終點紅綠燈（${bwdCompass}）`;

    const trHtml = d.turn_restrictions.length
      ? d.turn_restrictions.map((tr) => {
          const veh = [tr.applies_car ? '汽' : '', tr.applies_bigbike ? '重' : '', tr.applies_scooter ? '白' : ''].filter(Boolean).join('/');
          const isTimed = typeof tr.is_timed === 'boolean'
            ? tr.is_timed
            : (tr.time_windows.length > 0 || (String(tr.days || 'all').toLowerCase() !== 'all'));
          const twText = tr.time_windows_text
            || (tr.time_windows.length ? tr.time_windows.map((w) => `${w.time_from}–${w.time_to}`).join('、') : '全天');
          return `
            <div class="list-item">
              <div class="list-item-top">
                <span>
                  <span class="tag ${isTimed ? 'tag-amber' : 'tag-red'}">${isTimed ? '⏰ 限時' : '🔴 全天'} #${tr.restriction_id}</span>
                  <span class="tag">${esc(veh || '無')}</span>
                </span>
                <button class="btn btn-danger btn-sm btn-del-tr" data-rid="${tr.restriction_id}">刪除</button>
              </div>
              <div style="font-size:12.5px;font-weight:600;">${tr.path_labels.map(esc).join(' → ')}</div>
              <div class="muted">${esc(formatDaysZh(tr.days))} · ${esc(twText)} · ${esc(tr.source)}</div>
            </div>`;
        }).join('')
      : '<div class="muted">此路段目前無禁轉規則。按 <b>7</b> 鍵可直接點選新增。</div>';

    $('inspectorBody').innerHTML = `
      <div class="card">
        <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:8px;margin-bottom:6px;">
          <div>
            <div class="road-title-main">${esc(rTitle)}</div>
            <div style="margin-top:3px;display:flex;gap:5px;flex-wrap:wrap;align-items:center;">
              <span class="tag tag-blue">#${d.link_id}</span>
              <span class="tag">${d.length_m} m</span>
              <span class="tag">${esc(d.source)}</span>
            </div>
          </div>
        </div>
        <div class="dir-banner">
          <div><span class="dir-dot-a">● A 起點</span> ${esc(d.from_cross_name || `節點 #${d.from_node}`)} → <span class="dir-dot-b">● B 終點</span> ${esc(d.to_cross_name || `節點 #${d.to_node}`)}</div>
          <div class="muted">正向行向：<b>${esc(fwdCompass)}</b>（${d.fwd_bearing_deg != null ? `${d.fwd_bearing_deg}°` : '-'}）· 共 ${d.coords.length} 頂點</div>
        </div>
        ${(d.junction_groups && d.junction_groups.length) ? `
          <div class="list-item" style="border-color:rgba(168,85,247,0.5);margin-bottom:8px;padding:6px 8px;">
            <div style="font-size:11.5px;color:#d8b4fe;margin-bottom:4px;font-weight:700;">💠 所屬／鄰接複合路口：</div>
            <div class="btn-row">
              ${d.junction_groups.map((jg) => `<button type="button" class="btn btn-purple btn-sm btn-jump-jg" data-jid="${jg.junction_id}">💠 #${jg.junction_id} ${esc(jg.name || '複合路口')}${jg.has_signal ? ' 🚦' : ''}${jg.is_internal ? ' (內部短段)' : ''}</button>`).join('')}
            </div>
          </div>` : ''}

        <div class="form-grid">
          <div class="form-row"><label>路名 (name)</label><input id="fName" value="${esc(d.name)}" /></div>
          <div class="form-row"><label>公路編號 (route_ref)</label><input id="fRef" value="${esc(d.route_ref)}" /></div>
          <div class="form-row"><label>道路等級</label>
            <select id="fClass">${ROAD_CLASSES.map(([v, l]) => `<option value="${v}" ${v === d.road_class ? 'selected' : ''}>${l}</option>`).join('')}</select>
          </div>
          <div class="form-row"><label>道路型態</label>
            <select id="fForm">${ROAD_FORMS.map(([v, l]) => `<option value="${v}" ${v === d.road_form ? 'selected' : ''}>${l}</option>`).join('')}</select>
          </div>
        </div>
        <div class="form-row"><label>通行方向 (oneway)</label>
          <select id="fOneway">
            <option value="both" ${d.oneway === 'both' ? 'selected' : ''}>雙向通行 (both)</option>
            <option value="forward" ${d.oneway === 'forward' ? 'selected' : ''}>正向單行（${esc(fwdCompass)}${esc(fwdCross)}・A→B）</option>
            <option value="backward" ${d.oneway === 'backward' ? 'selected' : ''}>反向單行（${esc(bwdCompass)}${esc(bwdCross)}・B→A）</option>
            <option value="closed" ${d.oneway === 'closed' ? 'selected' : ''}>封閉禁行 (closed)</option>
          </select>
        </div>
        <div class="form-grid">
          <div class="form-row"><label>正向速限（A→B ${esc(fwdCompass)}）</label><input id="fSpdFwd" type="number" min="10" max="120" value="${d.speed_fwd_kmh}" /></div>
          <div class="form-row"><label>反向速限（B→A ${esc(bwdCompass)}）</label><input id="fSpdBwd" type="number" min="10" max="120" value="${d.speed_bwd_kmh}" /></div>
          <div class="form-row"><label>路寬等級 (1–5)</label><input id="fWidth" type="number" min="1" max="5" value="${d.width_level}" /></div>
          <div class="form-row"><label>限高 / 限重 (m / t)</label>
            <div style="display:flex;gap:4px;">
              <input id="fHeight" type="number" step="0.1" min="0" value="${d.height_limit_m}" title="限高 (m)" />
              <input id="fWeight" type="number" step="0.5" min="0" value="${d.weight_limit_t}" title="限重 (t)" />
            </div>
          </div>
        </div>

        <div class="section-title">車種權限與結構屬性</div>
        <div class="check-grid">
          <label class="check-box"><input id="fCar" type="checkbox" ${d.allow_car ? 'checked' : ''} />🚗 汽車</label>
          <label class="check-box"><input id="fBig" type="checkbox" ${d.allow_bigbike ? 'checked' : ''} />🏍️ 重機</label>
          <label class="check-box"><input id="fScooter" type="checkbox" ${d.allow_scooter ? 'checked' : ''} />🛵 白牌</label>
          <label class="check-box"><input id="fElev" type="checkbox" ${d.is_elevated ? 'checked' : ''} />高架</label>
          <label class="check-box"><input id="fTun" type="checkbox" ${d.is_tunnel ? 'checked' : ''} />隧道</label>
          <label class="check-box"><input id="fRamp" type="checkbox" ${d.is_ramp ? 'checked' : ''} />匝道</label>
        </div>

        <div class="section-title">🚦 路口紅綠燈號誌與國道連動</div>
        <div style="display:flex;flex-direction:column;gap:5px;margin-bottom:8px;">
          <label class="check-box"><input id="fSigF" type="checkbox" ${d.signal_fwd ? 'checked' : ''} />🚦 ${esc(sigFwdText)}</label>
          <label class="check-box"><input id="fSigB" type="checkbox" ${d.signal_bwd ? 'checked' : ''} />🚦 ${esc(sigBwdText)}</label>
          <label class="check-box"><input id="fFwConn" type="checkbox" ${d.freeway_connected ? 'checked' : ''} />國道連動 (freeway_connected)</label>
        </div>

        <div class="form-row"><label>修改備註 (將存入 custom_overrides.json)</label><input id="fNote" type="text" placeholder="選填" /></div>

        <div class="btn-row">
          <button id="btnSaveLink" class="btn btn-primary">儲存屬性修改</button>
          <button id="btnGoEditGeom" class="btn btn-amber">拉線編輯</button>
          <button id="btnCloseLink" class="btn btn-danger btn-sm">封閉此路</button>
        </div>
      </div>

      <div class="card">
        <h4>🛣️ 車道箭頭編輯器 <span class="badge" id="laneCountBadge">0</span></h4>
        <div id="laneEditorMount"></div>
      </div>

      <div class="card">
        <h4>🟦 白牌兩段式左轉</h4>
        <div class="btn-row" style="flex-direction:column;">
          <button id="btnInspHookFwd" class="btn btn-sm ${hasFwdHook ? 'btn-danger' : 'btn-success'}">${hasFwdHook ? '✓ 已設：' : '+ 新增：'}${esc(fwdLabel)} 待轉</button>
          <button id="btnInspHookBwd" class="btn btn-sm ${hasBwdHook ? 'btn-danger' : 'btn-success'}">${hasBwdHook ? '✓ 已設：' : '+ 新增：'}${esc(bwdLabel)} 待轉</button>
        </div>
      </div>

      <div class="card">
        <h4>🚫 相關禁轉規則 (${d.turn_restrictions.length})</h4>
        ${trHtml}
      </div>

      <div class="card">
        <h4>🔗 相連路段 (${d.incidents.length})</h4>
        <div class="muted" style="line-height:1.8;">${d.incidents.slice(0, 14).map((x) => `<a href="#" class="jump-link" data-lid="${x.link_id}" style="color:#7dd3fc;">${esc(x.name)}${x.compass ? `(${esc(x.compass)})` : ''} #${x.link_id}</a>`).join('、') || '無'}</div>
      </div>`;

    renderLaneEditorBlock(d);

    $('btnSaveLink').onclick = async () => {
      const updates = {
        name: $('fName').value.trim(),
        route_ref: $('fRef').value.trim(),
        road_class: $('fClass').value,
        road_form: $('fForm').value,
        oneway: $('fOneway').value,
        width_level: Number($('fWidth').value) || 2,
        speed_fwd_kmh: Number($('fSpdFwd').value) || 40,
        speed_bwd_kmh: Number($('fSpdBwd').value) || 40,
        height_limit_m: Number($('fHeight').value) || 0,
        weight_limit_t: Number($('fWeight').value) || 0,
        allow_car: $('fCar').checked ? 1 : 0,
        allow_bigbike: $('fBig').checked ? 1 : 0,
        allow_scooter: $('fScooter').checked ? 1 : 0,
        is_elevated: $('fElev').checked ? 1 : 0,
        is_tunnel: $('fTun').checked ? 1 : 0,
        is_ramp: $('fRamp').checked ? 1 : 0,
        signal_fwd: $('fSigF').checked ? 1 : 0,
        signal_bwd: $('fSigB').checked ? 1 : 0,
        freeway_connected: $('fFwConn').checked ? 1 : 0,
      };
      const res = await apiPost('/api/link/update', { link_id: d.link_id, updates, note: $('fNote').value.trim() });
      if (res.ok) {
        const savedName = roadDisplayName(res.link.name, res.link.route_ref, d.link_id);
        showToast(`已更新 ${savedName} (#${d.link_id}) 並同步寫入永久覆寫檔`);
        state.selectedLinkDetail = res.link;
        renderInspector(res.link);
        await fetchViewport();
        await refreshStatus();
        loadOverridesList();
      } else {
        showToast(res.error || '更新失敗', true);
      }
    };

    $('btnGoEditGeom').onclick = () => setTool('edit_geom');
    $('btnCloseLink').onclick = async () => {
      if (!confirm(`確定要封閉 ${rTitle} (#${d.link_id}) 嗎？`)) return;
      const res = await apiPost('/api/link/delete', { link_id: d.link_id, hard_delete: false });
      if (res.ok) {
        showToast(`已封閉 ${rTitle} (#${d.link_id})`);
        await fetchViewport();
        await refreshStatus();
        loadOverridesList();
        await selectLink(d.link_id);
      } else {
        showToast(res.error || '封閉失敗', true);
      }
    };

    $('btnInspHookFwd').onclick = () => toggleTwoStage(d.link_id, 'forward', !hasFwdHook);
    $('btnInspHookBwd').onclick = () => toggleTwoStage(d.link_id, 'backward', !hasBwdHook);

    document.querySelectorAll('.btn-del-tr').forEach((btn) => {
      btn.onclick = async () => {
        const rid = Number(btn.dataset.rid);
        const res = await apiPost('/api/turn_restriction/delete', { restriction_id: rid });
        if (res.ok) {
          showToast(`已刪除禁轉規則 #${rid}`);
          await fetchViewport();
          await refreshStatus();
          loadOverridesList();
          await selectLink(d.link_id);
        } else {
          showToast(res.error || '刪除禁轉失敗', true);
        }
      };
    });

    document.querySelectorAll('.jump-link').forEach((a) => {
      a.onclick = (ev) => {
        ev.preventDefault();
        selectLink(Number(a.dataset.lid));
      };
    });
    document.querySelectorAll('.btn-jump-jg').forEach((btn) => {
      btn.onclick = () => selectJunctionGroup(Number(btn.dataset.jid));
    });
  }

  // ---------------------------------------------------------------------------
  // Tester Reports Inbox Tab (Contract B)
  // ---------------------------------------------------------------------------
  function placeReportPin(lon, lat) {
    if (state.reportMarker) { state.reportMarker.remove(); state.reportMarker = null; }
    const el = document.createElement('div');
    el.className = 'report-pin';
    el.textContent = '!';
    state.reportMarker = new maplibregl.Marker({ element: el }).setLngLat([lon, lat]).addTo(map);
  }

  async function loadReportsList(doSync = false) {
    try {
      const data = await apiGet(`/api/reports?status=${encodeURIComponent(state.reportStatusFilter)}&sync=${doSync ? '1' : '0'}`);
      state.reportsData = data;
      $('repCountBadge').textContent = String(data.pending_count || 0);
      $('repPendingCnt').textContent = String(data.pending_count || 0);
      $('repResolvedCnt').textContent = String(data.resolved_count || 0);
      $('reportsSub').innerHTML = data.r2_configured
        ? '已連線私有 R2 <code>osm/reports/</code> 雙向同步'
        : '本機收件匣模式（未偵測到 <code>.env.r2</code>）';

      const list = data.reports || [];
      if (!list.length) {
        $('reportsList').innerHTML = '<div class="muted">目前此篩選條件下沒有測試者回報。</div>';
        return;
      }

      $('reportsList').innerHTML = list.map((r, i) => {
        const meta = REPORT_CATEGORY_META[r.category] || { label: r.category, cls: '' };
        const isPending = r.status !== 'resolved';
        const spdTxt = r.reported_speed_limit_kmh ? ` · 速限 ${r.reported_speed_limit_kmh}km/h` : '';
        const camTxt = r.camera_id ? ` · 測速 #${r.camera_id}` : '';
        const linkTxt = r.link_id ? ` · 路段 #${r.link_id}` : '';
        const who = r.reporter_label || r.reporter_key_id || 'anonymous';
        const ts = String(r.created_at || r.received_at || '').replace('T', ' ').slice(0, 19);
        return `
          <div class="list-item" style="opacity:${isPending ? 1 : 0.65}">
            <div class="list-item-top">
              <span class="tag ${meta.cls}">${esc(meta.label)}</span>
              <span class="muted">${esc(ts)}</span>
            </div>
            <div style="font-size:12.5px;font-weight:600;margin-bottom:3px;">
              ${esc(r.road_name || `${Number(r.lat).toFixed(5)}, ${Number(r.lon).toFixed(5)}`)}${esc(camTxt)}${esc(spdTxt)}${esc(linkTxt)}
            </div>
            ${r.note ? `<div style="font-size:12px;margin-bottom:4px;">💬 ${esc(r.note)}</div>` : ''}
            <div class="muted" style="margin-bottom:6px;">
              車種：${esc(r.vehicle_mode || 'car')} · 回報者：${esc(who)} · 版本：${esc(r.app_version || '-')}/${esc(r.map_version || '-')}
            </div>
            <div class="btn-row">
              <button class="btn btn-primary btn-sm rep-fly" data-idx="${i}">📍 定位</button>
              ${r.camera_id ? `<button class="btn btn-amber btn-sm rep-edit-cam" data-idx="${i}">✏️ 編輯測速</button>` : ''}
              ${r.camera_id ? `<button class="btn btn-danger btn-sm rep-del-cam" data-idx="${i}">🗑️ 刪測速</button>` : ''}
              ${!r.camera_id && (r.category === 'camera_missing' || r.category === 'camera_exists') ? `<button class="btn btn-purple btn-sm rep-add-cam" data-idx="${i}">📷 新增測速</button>` : ''}
              ${isPending
                ? `<button class="btn btn-success btn-sm rep-resolve" data-rid="${esc(r.report_id)}" data-act="resolved">✅ 已處理</button>`
                : `<button class="btn btn-secondary btn-sm rep-resolve" data-rid="${esc(r.report_id)}" data-act="reopen">↩ 重開</button>`}
            </div>
          </div>`;
      }).join('');

      document.querySelectorAll('.rep-fly').forEach((btn) => {
        btn.onclick = () => {
          const r = list[Number(btn.dataset.idx)];
          placeReportPin(Number(r.lon), Number(r.lat));
          map.flyTo({ center: [Number(r.lon), Number(r.lat)], zoom: 18 });
          if (r.camera_id) setTimeout(() => selectCamera(Number(r.camera_id)), 380);
          else if (r.link_id) setTimeout(() => selectLink(Number(r.link_id)), 380);
          else if (isMobileLayout()) setSheetState('collapsed', `📍 ${r.road_name || '回報位置'}`);
        };
      });

      document.querySelectorAll('.rep-edit-cam').forEach((btn) => {
        btn.onclick = () => {
          const r = list[Number(btn.dataset.idx)];
          placeReportPin(Number(r.lon), Number(r.lat));
          map.flyTo({ center: [Number(r.lon), Number(r.lat)], zoom: 18 });
          selectCamera(Number(r.camera_id));
        };
      });

      document.querySelectorAll('.rep-del-cam').forEach((btn) => {
        btn.onclick = async () => {
          const r = list[Number(btn.dataset.idx)];
          if (!confirm(`確定依據此回報刪除測速點 #${r.camera_id} 並標記回報已處理嗎？`)) return;
          const dres = await apiPost('/api/camera/delete', {
            camera_id: Number(r.camera_id),
            note: `依據測試回報 ${r.report_id} 刪除`,
          });
          if (!dres.ok) {
            showToast(dres.error || '刪除測速失敗（可能已刪除）', true);
          } else {
            showToast(`已刪除測速 #${r.camera_id}`);
          }
          await apiPost(`/api/reports/${encodeURIComponent(r.report_id)}/resolve`, {
            action: 'resolved',
            resolution_note: `已於編輯器刪除測速 #${r.camera_id}`,
          });
          await fetchViewport();
          await refreshStatus();
          loadOverridesList();
          loadReportsList(false);
        };
      });

      document.querySelectorAll('.rep-add-cam').forEach((btn) => {
        btn.onclick = () => {
          const r = list[Number(btn.dataset.idx)];
          placeReportPin(Number(r.lon), Number(r.lat));
          map.flyTo({ center: [Number(r.lon), Number(r.lat)], zoom: 18 });
          setTool('camera');
          beginNewCameraDraft({
            lon: Number(r.lon),
            lat: Number(r.lat),
            camera_type: REPORT_CAM_TYPE_MAP[r.camera_type] || 'fixed_speed',
            speed_limit_kmh: r.reported_speed_limit_kmh || 50,
            road_name: r.road_name || '',
            heading_deg: r.heading_deg != null ? r.heading_deg : '',
            link_id: r.link_id || '',
            note: `依據回報 ${r.report_id} 新增：${r.note || ''}`.trim(),
          });
        };
      });

      document.querySelectorAll('.rep-resolve').forEach((btn) => {
        btn.onclick = async () => {
          const rid = btn.dataset.rid;
          const act = btn.dataset.act;
          const res = await apiPost(`/api/reports/${encodeURIComponent(rid)}/resolve`, { action: act });
          if (res.ok) {
            showToast(act === 'resolved' ? '已標記回報為已處理' : '已重新開啟回報');
            loadReportsList(false);
            refreshStatus();
          } else {
            showToast(res.error || '操作失敗', true);
          }
        };
      });
    } catch (e) {
      console.error('Reports load error:', e);
    }
  }

  // ---------------------------------------------------------------------------
  // Legacy vs OSM Ghost Overlay, Hotspot Clusters & Diff Review Tab
  // ---------------------------------------------------------------------------
  function activeDiffCategoriesList() {
    return DIFF_CATEGORIES.filter((c) => state.diffCategories.has(c.key)).map((c) => c.key);
  }

  function clearDiffSources() {
    for (const src of ['legacy-ghost', 'diff-clusters', 'diff-items', 'diff-points']) {
      if (map.getSource(src)) map.getSource(src).setData(emptyFC());
    }
  }

  function scheduleDiffViewportFetch() {
    if (!state.indexReady) return;
    const wantGhost = $('chkLegacyGhost') && $('chkLegacyGhost').checked;
    const wantDiffs = $('chkDiffOverlay') && $('chkDiffOverlay').checked;
    if (!wantGhost && !wantDiffs) {
      if (state.diffFetchTimer) { clearTimeout(state.diffFetchTimer); state.diffFetchTimer = null; }
      if (state.diffAbortCtrl) { state.diffAbortCtrl.abort(); state.diffAbortCtrl = null; }
      clearDiffSources();
      return;
    }
    if (state.diffFetchTimer) clearTimeout(state.diffFetchTimer);
    state.diffFetchTimer = setTimeout(fetchDiffViewport, 160);
  }

  async function fetchDiffViewport() {
    const wantGhost = $('chkLegacyGhost') && $('chkLegacyGhost').checked;
    const wantDiffs = $('chkDiffOverlay') && $('chkDiffOverlay').checked;
    if (!wantGhost && !wantDiffs) {
      if (state.diffAbortCtrl) { state.diffAbortCtrl.abort(); state.diffAbortCtrl = null; }
      clearDiffSources();
      return;
    }
    if (state.diffAbortCtrl) {
      state.diffAbortCtrl.abort();
      state.diffAbortCtrl = null;
    }
    const ctrl = new AbortController();
    state.diffAbortCtrl = ctrl;

    const b = map.getBounds();
    const z = map.getZoom();
    const cats = activeDiffCategoriesList();
    const qs = new URLSearchParams({
      min_lon: b.getWest().toFixed(6),
      min_lat: b.getSouth().toFixed(6),
      max_lon: b.getEast().toFixed(6),
      max_lat: b.getNorth().toFixed(6),
      zoom: z.toFixed(2),
      ghost: wantGhost ? '1' : '0',
      diffs: wantDiffs ? '1' : '0',
      categories: cats.length ? cats.join(',') : '__none__',
      hide_reviewed: state.diffStatusFilter === 'pending' ? '1' : '0',
    });

    try {
      const r = await fetch(`/api/diff/viewport?${qs.toString()}`, { signal: ctrl.signal });
      if (r.status === 401) { window.location.replace('/login'); return; }
      const data = await r.json();
      if (state.diffAbortCtrl === ctrl) state.diffAbortCtrl = null;
      if (!data.ok || !data.available) {
        clearDiffSources();
        return;
      }
      if (map.getSource('legacy-ghost')) {
        map.getSource('legacy-ghost').setData(wantGhost && data.ghost ? data.ghost : emptyFC());
      }
      if (data.mode === 'clusters') {
        if (map.getSource('diff-clusters')) map.getSource('diff-clusters').setData(wantDiffs && data.diffs ? data.diffs : emptyFC());
        if (map.getSource('diff-items')) map.getSource('diff-items').setData(emptyFC());
        if (map.getSource('diff-points')) map.getSource('diff-points').setData(emptyFC());
      } else if (data.mode === 'items') {
        if (map.getSource('diff-clusters')) map.getSource('diff-clusters').setData(emptyFC());
        if (map.getSource('diff-items')) map.getSource('diff-items').setData(wantDiffs && data.diffs ? data.diffs : emptyFC());
        if (map.getSource('diff-points')) map.getSource('diff-points').setData(wantDiffs && data.diff_points ? data.diff_points : emptyFC());
      } else {
        if (map.getSource('diff-clusters')) map.getSource('diff-clusters').setData(emptyFC());
        if (map.getSource('diff-items')) map.getSource('diff-items').setData(emptyFC());
        if (map.getSource('diff-points')) map.getSource('diff-points').setData(emptyFC());
      }
      if (state.diffInBbox && $('pane-diffs') && $('pane-diffs').classList.contains('active')) {
        state.diffOffset = 0;
        loadDiffList();
      }
    } catch (e) {
      if (e && e.name === 'AbortError') return;
      console.error('Diff viewport error:', e);
    }
  }

  function updateDiffSummaryUI(data) {
    const rc = (data && data.review_counts) || {};
    const avail = !!(data && data.available);
    state.diffAvailable = avail;
    state.diffSummary = data || null;
    if ($('diffCountBadge')) {
      $('diffCountBadge').textContent = String(avail ? (rc.pending_default ?? rc.pending ?? 0) : 0);
    }
    if ($('diffUnavailableBox')) {
      $('diffUnavailableBox').classList.toggle('hidden', avail);
    }
    if ($('diffStatsBar')) {
      $('diffStatsBar').classList.toggle('hidden', !avail);
    }
    if (avail) {
      if ($('diffStatHigh')) $('diffStatHigh').textContent = Number(rc.pending_high || 0).toLocaleString();
      if ($('diffStatPending')) $('diffStatPending').textContent = Number(rc.pending || 0).toLocaleString();
      if ($('diffStatDone')) $('diffStatDone').textContent = Number((rc.resolved || 0) + (rc.ignored || 0)).toLocaleString();
      const bt = data.built_at ? `建置：${data.built_at}` : '已載入差異資料庫';
      if ($('diffSummaryLine')) $('diffSummaryLine').textContent = `${bt}（共 ${Number(rc.total || 0).toLocaleString()} 筆）`;
    } else if ($('diffSummaryLine')) {
      $('diffSummaryLine').textContent = '尚未偵測到 legacy_osm_diff.sqlite';
    }
    renderDiffCategoryChips();
  }

  async function loadDiffSummary() {
    try {
      const data = await apiGet('/api/diff/summary');
      updateDiffSummaryUI(data);
    } catch (e) {
      console.error('Diff summary error:', e);
    }
  }

  function renderDiffCategoryChips() {
    const bar = $('diffCatBar');
    if (!bar) return;
    const catCounts = (state.diffSummary && state.diffSummary.category_counts) || {};
    bar.innerHTML = DIFF_CATEGORIES.map((c) => {
      const active = state.diffCategories.has(c.key);
      const cnt = catCounts[c.key] != null ? ` ${Number(catCounts[c.key]).toLocaleString()}` : '';
      return `<button type="button" class="diff-cat-chip${active ? ' active' : ''}" data-cat="${c.key}" style="--chip-color:${c.color}">`
        + `<span class="diff-cat-dot" style="background:${c.color}"></span>${esc(c.short)}<span>${cnt}</span></button>`;
    }).join('');
    bar.querySelectorAll('.diff-cat-chip').forEach((btn) => {
      btn.onclick = () => {
        const key = btn.dataset.cat;
        if (state.diffCategories.has(key)) state.diffCategories.delete(key);
        else state.diffCategories.add(key);
        state.diffOffset = 0;
        renderDiffCategoryChips();
        renderLegend(state.colorMode);
        scheduleDiffViewportFetch();
        loadDiffList();
      };
    });
  }

  function diffFieldValueLabel(key, val) {
    if (val == null || val === '') return '—';
    if (key === 'oneway') return onewayLabelZh(String(val));
    if (['allow_car', 'allow_bigbike', 'allow_scooter'].includes(key)) return Number(val) ? '可通行' : '禁行';
    if (['is_elevated', 'is_tunnel', 'is_ramp', 'signal_fwd', 'signal_bwd'].includes(key)) return Number(val) ? '是' : '否';
    if (['speed_fwd_kmh', 'speed_bwd_kmh'].includes(key)) return `${val} km/h`;
    return String(val);
  }

  function renderDiffComparisonTable(detail) {
    const leg = detail.legacy_props || {};
    const osm = detail.live_osm_props || detail.osm_props || {};
    const fields = [
      ['name', '路名'],
      ['route_ref', '編號'],
      ['road_class', '等級'],
      ['road_form', '型態'],
      ['oneway', '單雙向'],
      ['speed_fwd_kmh', '正向速限'],
      ['speed_bwd_kmh', '反向速限'],
      ['allow_car', '汽車'],
      ['allow_bigbike', '重機'],
      ['allow_scooter', '白牌'],
      ['is_elevated', '高架'],
      ['is_tunnel', '隧道'],
      ['is_ramp', '匝道'],
      ['signal_fwd', '正向號誌'],
      ['signal_bwd', '反向號誌'],
    ];
    const hasOsm = detail.osm_link_id != null && Object.keys(osm).length > 0;
    const srcBadge = detail.osm_props_source === 'live_gpkg'
      ? '<span class="tag tag-green">即時主圖資</span>'
      : (detail.osm_props_source === 'snapshot' ? '<span class="tag">比對快照</span>' : '<span class="tag tag-red">OSM 缺漏</span>');
    const rows = fields
      .filter(([k]) => leg[k] !== undefined || (hasOsm && osm[k] !== undefined))
      .map(([k, label]) => {
        const lv = diffFieldValueLabel(k, leg[k]);
        const ov = hasOsm ? diffFieldValueLabel(k, osm[k]) : '（無對應）';
        const changed = hasOsm && String(leg[k] ?? '') !== String(osm[k] ?? '');
        return `<tr class="${changed ? 'diff-row-changed' : ''}"><td>${esc(label)}</td><td>${esc(lv)}</td><td>${esc(ov)}</td></tr>`;
      }).join('');

    const suggKeys = Object.keys(detail.suggested_updates || {});
    const hasSugg = detail.osm_link_id != null && suggKeys.length > 0;
    const statusMap = { pending: '待確認', resolved: '已解決', ignored: '已忽略' };
    return `
      <div class="diff-detail-box" data-stop-click="1">
        <div style="display:flex;justify-content:space-between;align-items:center;gap:6px;margin-bottom:4px;">
          <span class="muted">原圖資 #${detail.legacy_link_id ?? '—'} vs OSM #${detail.osm_link_id ?? '缺漏'}</span>
          ${srcBadge}
        </div>
        <table class="diff-compare-table">
          <thead><tr><th style="width:28%;">欄位</th><th style="width:36%;">原圖資</th><th style="width:36%;">目前 OSM</th></tr></thead>
          <tbody>${rows || '<tr><td colspan="3" class="muted">無屬性可對照</td></tr>'}</tbody>
        </table>
        <div class="btn-row" style="margin-bottom:6px;">
          ${detail.osm_link_id != null
            ? `<button class="btn btn-primary btn-sm diff-act-select-osm" data-lid="${detail.osm_link_id}">🎯 選取此 OSM 路段編輯</button>`
            : `<button class="btn btn-amber btn-sm diff-act-draw-new">✏️ 切換畫新路工具補繪</button>`}
          ${hasSugg
            ? `<button class="btn btn-purple btn-sm diff-act-apply-sugg" data-did="${detail.diff_id}">⚡ 套用原圖資屬性 (${suggKeys.length})</button>`
            : ''}
        </div>
        <div class="form-row" style="margin-bottom:6px;">
          <input class="diff-note-input" type="text" placeholder="審閱備註（選填）" value="${esc(detail.review_note || '')}" />
        </div>
        <div class="btn-row">
          <button class="btn btn-success btn-sm diff-act-review" data-key="${esc(detail.diff_key)}" data-st="resolved">✅ 標記已解決</button>
          <button class="btn btn-secondary btn-sm diff-act-review" data-key="${esc(detail.diff_key)}" data-st="ignored">🙈 正常差異(忽略)</button>
          <button class="btn btn-sm diff-act-review" data-key="${esc(detail.diff_key)}" data-st="pending">↩ 重設待確認</button>
        </div>
        <div class="muted" style="margin-top:4px;">目前狀態：<b>${statusMap[detail.review_status] || detail.review_status}</b>${detail.review_updated_at ? ` · ${esc(detail.review_updated_at)}` : ''}</div>
      </div>`;
  }

  function flashDiffHighlight(detail) {
    if (!map.getSource('diff-highlight')) return;
    if (state.diffFlashTimer) { clearTimeout(state.diffFlashTimer); state.diffFlashTimer = null; }
    if (!detail || !Array.isArray(detail.coords) || detail.coords.length < 2) {
      map.getSource('diff-highlight').setData(emptyFC());
      return;
    }
    const fc = {
      type: 'FeatureCollection',
      features: [{ type: 'Feature', geometry: { type: 'LineString', coordinates: detail.coords }, properties: {} }],
    };
    map.getSource('diff-highlight').setData(fc);
    let blinks = 0;
    const pulse = () => {
      if (!map.getLayer('diff-highlight-layer')) return;
      map.setPaintProperty('diff-highlight-layer', 'line-opacity', blinks % 2 === 0 ? 0.92 : 0.25);
      blinks += 1;
      if (blinks < 6) {
        state.diffFlashTimer = setTimeout(pulse, 260);
      } else {
        map.setPaintProperty('diff-highlight-layer', 'line-opacity', 0.72);
      }
    };
    pulse();
  }

  function ensureGhostAndDiffOn(enableGhost) {
    let changed = false;
    if (enableGhost && $('chkLegacyGhost') && !$('chkLegacyGhost').checked) {
      $('chkLegacyGhost').checked = true;
      if ($('mChkLegacyGhost')) $('mChkLegacyGhost').checked = true;
      changed = true;
    }
    if ($('chkDiffOverlay') && !$('chkDiffOverlay').checked) {
      $('chkDiffOverlay').checked = true;
      if ($('mChkDiffOverlay')) $('mChkDiffOverlay').checked = true;
      changed = true;
    }
    if (changed) {
      renderLegend(state.colorMode);
      fetchDiffViewport();
    }
  }

  async function openDiffItem(diffId, flyToItem = true) {
    try {
      const res = await apiGet(`/api/diff/item/${diffId}`);
      if (!res.ok || !res.item) {
        showToast(res.error || '無法讀取差異詳情', true);
        return;
      }
      const d = res.item;
      state.selectedDiffId = d.diff_id;
      state.selectedDiffDetail = d;
      if (flyToItem) {
        ensureGhostAndDiffOn(true);
        map.flyTo({ center: [d.center_lon, d.center_lat], zoom: Math.max(map.getZoom(), 17.5) });
      }
      flashDiffHighlight(d);
      if (!state.diffItems.some((it) => it.diff_id === d.diff_id)) {
        state.diffItems = [d, ...state.diffItems];
      }
      renderDiffListUI();
      const cardEl = document.querySelector(`.diff-card[data-did="${d.diff_id}"]`);
      if (cardEl) cardEl.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    } catch (e) {
      showToast(`載入差異詳情失敗：${e.message}`, true);
    }
  }

  async function openDiffItemFromMap(diffId) {
    if (!$('pane-diffs') || !$('pane-diffs').classList.contains('active')) {
      switchTab('diffs');
    }
    await openDiffItem(diffId, false);
    if (isMobileLayout()) setSheetState('half', '差異對照詳情');
  }

  async function submitDiffReview(diffKey, status, note) {
    const res = await apiPost('/api/diff/review', { diff_key: diffKey, status, note: note || '' });
    if (!res.ok) {
      showToast(res.error || '更新審閱狀態失敗', true);
      return;
    }
    const labels = { pending: '已重設為待確認', resolved: '已標記為已解決', ignored: '已標記為正常差異（忽略）' };
    showToast(labels[status] || '已更新狀態');
    if (state.selectedDiffDetail && state.selectedDiffDetail.diff_key === diffKey) {
      state.selectedDiffDetail.review_status = status;
      state.selectedDiffDetail.review_note = res.review.note;
      state.selectedDiffDetail.review_updated_at = res.review.updated_at;
    }
    await loadDiffSummary();
    await loadDiffList();
    scheduleDiffViewportFetch();
  }

  async function applyDiffSuggestedUpdates(detail) {
    if (!detail || detail.osm_link_id == null || !detail.suggested_updates) return;
    const upd = detail.suggested_updates;
    const keys = Object.keys(upd);
    if (!keys.length) return;
    const ok = confirm(`確定將原圖資建議屬性套用至 OSM 路段 #${detail.osm_link_id}？\n更新欄位：${keys.join(', ')}\n\n套用後支援 Ctrl+Z 復原，並自動標記此差異為「已解決」。`);
    if (!ok) return;
    const res = await apiPost('/api/link/update', {
      link_id: Number(detail.osm_link_id),
      updates: upd,
      note: `依據原圖資差異 #${detail.diff_id} (${detail.title}) 套用屬性`,
    });
    if (!res.ok) {
      showToast(res.error || '套用原圖資屬性失敗', true);
      return;
    }
    showToast(`已套用原圖資屬性至 OSM #${detail.osm_link_id}`);
    await fetchViewport();
    await refreshStatus();
    loadOverridesList();
    await submitDiffReview(detail.diff_key, 'resolved', `已一鍵套用原圖資屬性：${keys.join(', ')}`);
    await openDiffItem(detail.diff_id, false);
  }

  function renderDiffListUI() {
    const listEl = $('diffList');
    if (!listEl) return;
    if (!state.diffAvailable) {
      listEl.innerHTML = '';
      if ($('diffPager')) $('diffPager').classList.add('hidden');
      return;
    }
    if (!state.diffItems.length) {
      listEl.innerHTML = '<div class="muted" style="padding:10px 4px;">目前篩選條件下沒有差異項目。</div>';
      if ($('diffPager')) $('diffPager').classList.add('hidden');
      return;
    }
    const sevLabel = { high: '高', medium: '中', low: '低' };
    listEl.innerHTML = state.diffItems.map((it) => {
      const cm = DIFF_CAT_MAP[it.category] || { label: it.category, color: '#94a3b8', icon: '•' };
      const active = state.selectedDiffId === it.diff_id;
      const expanded = active && state.selectedDiffDetail && state.selectedDiffDetail.diff_id === it.diff_id;
      const revTag = it.review_status === 'resolved'
        ? '<span class="tag tag-green">已解決</span>'
        : (it.review_status === 'ignored' ? '<span class="tag">已忽略</span>' : '');
      return `
        <div class="diff-card${active ? ' active' : ''}" data-did="${it.diff_id}" style="--diff-color:${cm.color}">
          <div class="list-item-top">
            <span class="tag" style="border-color:${cm.color};color:${cm.color};">${cm.icon} ${esc(cm.short || cm.label)}</span>
            <div class="btn-row" style="gap:4px;">
              <span class="tag diff-sev-${esc(it.severity)}">${sevLabel[it.severity] || it.severity}</span>
              ${it.length_m ? `<span class="tag">${it.length_m}m</span>` : ''}
              ${revTag}
            </div>
          </div>
          <div class="diff-card-title">${esc(it.title || it.road_name || `#${it.diff_id}`)}</div>
          <div class="diff-card-detail">${esc(it.detail || '')}</div>
          ${expanded ? renderDiffComparisonTable(state.selectedDiffDetail) : ''}
        </div>`;
    }).join('');

    listEl.querySelectorAll('.diff-card').forEach((card) => {
      card.onclick = (ev) => {
        if (ev.target.closest('[data-stop-click]')) return;
        const did = Number(card.dataset.did);
        if (state.selectedDiffId === did && state.selectedDiffDetail) {
          state.selectedDiffId = null;
          state.selectedDiffDetail = null;
          flashDiffHighlight(null);
          renderDiffListUI();
          return;
        }
        openDiffItem(did, true);
      };
    });
    listEl.querySelectorAll('.diff-act-select-osm').forEach((btn) => {
      btn.onclick = (ev) => {
        ev.stopPropagation();
        const lid = Number(btn.dataset.lid);
        switchTab('inspector');
        selectLink(lid);
      };
    });
    listEl.querySelectorAll('.diff-act-draw-new').forEach((btn) => {
      btn.onclick = (ev) => {
        ev.stopPropagation();
        ensureGhostAndDiffOn(true);
        setTool('draw_road');
        showToast('已開啟畫新路工具，請參考洋紅虛線與航照描繪補齊');
      };
    });
    listEl.querySelectorAll('.diff-act-apply-sugg').forEach((btn) => {
      btn.onclick = (ev) => {
        ev.stopPropagation();
        if (state.selectedDiffDetail) applyDiffSuggestedUpdates(state.selectedDiffDetail);
      };
    });
    listEl.querySelectorAll('.diff-act-review').forEach((btn) => {
      btn.onclick = (ev) => {
        ev.stopPropagation();
        const box = btn.closest('.diff-detail-box');
        const noteEl = box ? box.querySelector('.diff-note-input') : null;
        submitDiffReview(btn.dataset.key, btn.dataset.st, noteEl ? noteEl.value : '');
      };
    });

    const pager = $('diffPager');
    if (pager) {
      const showPager = state.diffTotal > state.diffLimit;
      pager.classList.toggle('hidden', !showPager);
      if (showPager) {
        const start = state.diffOffset + 1;
        const end = Math.min(state.diffTotal, state.diffOffset + state.diffItems.length);
        $('diffPageInfo').textContent = `${start}–${end} / ${state.diffTotal.toLocaleString()}`;
        $('btnDiffPrev').disabled = state.diffOffset <= 0;
        $('btnDiffNext').disabled = (state.diffOffset + state.diffLimit) >= state.diffTotal;
      }
    }
  }

  async function loadDiffList() {
    if (!$('pane-diffs')) return;
    const cats = activeDiffCategoriesList();
    const qs = new URLSearchParams({
      category: cats.length ? cats.join(',') : '__none__',
      status: state.diffStatusFilter,
      q: state.diffQuery,
      in_bbox: state.diffInBbox ? '1' : '0',
      limit: String(state.diffLimit),
      offset: String(state.diffOffset),
    });
    if (state.diffInBbox) {
      const b = map.getBounds();
      qs.set('min_lon', b.getWest().toFixed(6));
      qs.set('min_lat', b.getSouth().toFixed(6));
      qs.set('max_lon', b.getEast().toFixed(6));
      qs.set('max_lat', b.getNorth().toFixed(6));
    }
    try {
      const data = await apiGet(`/api/diff/list?${qs.toString()}`);
      state.diffAvailable = !!data.available;
      state.diffTotal = Number(data.total || 0);
      state.diffItems = data.items || [];
      if (data.review_counts && state.diffSummary) {
        state.diffSummary.review_counts = data.review_counts;
        updateDiffSummaryUI(state.diffSummary);
      }
      renderDiffListUI();
    } catch (e) {
      console.error('Diff list error:', e);
    }
  }

  // ---------------------------------------------------------------------------
  // Overrides Manager Tab
  // ---------------------------------------------------------------------------
  const SECTION_LABELS = {
    added_links: '新增道路',
    geometry_overrides: '幾何拉線',
    split_links: '分割路段',
    deleted_links: '封閉／刪除',
    merged_nodes: '合併路口',
    link_overrides: '屬性覆寫',
    two_stage_left_turns: '兩段式待轉',
    turn_restrictions: '新增禁轉',
    turn_restriction_removals: '移除禁轉',
    camera_overrides: '測速／執法',
    lane_overrides: '車道箭頭',
    junction_groups: '複合路口',
  };

  async function loadOverridesList() {
    try {
      const ov = await apiGet('/api/overrides');
      const items = [];
      for (const [sec, label] of Object.entries(SECTION_LABELS)) {
        for (const r of (ov[sec] || [])) {
          items.push({ sec, label, r });
        }
      }
      if (!items.length) {
        $('overridesList').innerHTML = '<div class="muted">目前尚無手動覆寫規則。</div>';
        return;
      }
      $('overridesList').innerHTML = items.reverse().map(({ sec, label, r }) => {
        const lat = r.lat ?? r.center_lat ?? r.from_lat ?? (r.coords && r.coords[0] ? r.coords[0][1] : null);
        const lon = r.lon ?? r.center_lon ?? r.from_lon ?? (r.coords && r.coords[0] ? r.coords[0][0] : null);
        const enabled = r.enabled !== false;
        return `
          <div class="list-item" style="opacity:${enabled ? 1 : 0.55}">
            <div class="list-item-top">
              <span class="tag ${enabled ? 'tag-blue' : ''}">${esc(label)}</span>
              <div class="btn-row">
                ${lat != null && lon != null ? `<button class="btn btn-sm ov-fly" data-lat="${lat}" data-lon="${lon}" data-lid="${r.link_id_hint ?? ''}" data-cid="${r.camera_id_hint ?? ''}" data-jid="${r.junction_id_hint ?? ''}">飛往</button>` : ''}
                <button class="btn btn-sm ov-toggle" data-sec="${sec}" data-id="${esc(r.id)}" data-act="${enabled ? 'disable' : 'enable'}">${enabled ? '停用' : '啟用'}</button>
                <button class="btn btn-danger btn-sm ov-del" data-sec="${sec}" data-id="${esc(r.id)}">刪除</button>
              </div>
            </div>
            <div style="font-size:12px;">${esc(r.note || r.id)}</div>
          </div>`;
      }).join('');

      document.querySelectorAll('.ov-fly').forEach((btn) => {
        btn.onclick = () => {
          map.flyTo({ center: [Number(btn.dataset.lon), Number(btn.dataset.lat)], zoom: 17.5 });
          if (btn.dataset.jid) setTimeout(() => selectJunctionGroup(Number(btn.dataset.jid)), 400);
          else if (btn.dataset.cid) setTimeout(() => selectCamera(Number(btn.dataset.cid)), 400);
          else if (btn.dataset.lid) setTimeout(() => selectLink(Number(btn.dataset.lid)), 400);
        };
      });
      document.querySelectorAll('.ov-toggle').forEach((btn) => {
        btn.onclick = async () => {
          await apiPost('/api/overrides/mutate', { section: btn.dataset.sec, id: btn.dataset.id, action: btn.dataset.act });
          loadOverridesList();
          refreshStatus();
        };
      });
      document.querySelectorAll('.ov-del').forEach((btn) => {
        btn.onclick = async () => {
          if (!confirm('確定要從 custom_overrides.json 刪除此筆規則嗎？')) return;
          await apiPost('/api/overrides/mutate', { section: btn.dataset.sec, id: btn.dataset.id, action: 'delete' });
          loadOverridesList();
          refreshStatus();
        };
      });
    } catch (e) {
      console.error(e);
    }
  }

  // ---------------------------------------------------------------------------
  // Build Runner & Cloudflare R2 Publisher Tab
  // ---------------------------------------------------------------------------
  async function pollBuildStatus() {
    const st = await apiGet('/api/build/status');
    $('btnStartBuild').disabled = !!st.running;
    $('btnStopBuild').disabled = !st.running;
    if (st.started_at) {
      const stateTxt = st.running ? '編譯中...' : (st.exit_code === 0 ? '✅ 編譯成功' : `❌ 結束 (code=${st.exit_code})`);
      $('buildMeta').textContent = `${stateTxt} | 版本：${st.version} | 輸出：${st.out_dir}`;
    }
    if (st.logs && st.logs.length) {
      const el = $('buildLogs');
      el.textContent = st.logs.join('\n');
      el.scrollTop = el.scrollHeight;
    }
    if (st.running) {
      state.buildPollTimer = setTimeout(pollBuildStatus, 1000);
    } else if (st.exit_code === 0) {
      loadPublishReleases(false);
    }
  }

  function updatePublishStartButton() {
    const okDry = state.lastDryRun && !state.lastDryRun.exceeds_cap;
    const confirmed = $('pubConfirmChk').checked;
    $('btnPubStart').disabled = !(okDry && confirmed);
  }

  async function loadPublishReleases(checkRemote = false) {
    try {
      const data = await apiGet(`/api/publish/releases?check_remote=${checkRemote ? '1' : '0'}`);
      const rels = data.releases || [];
      const sel = $('pubReleaseSelect');
      const prevSel = $('pubPrevSelect');
      const curVal = sel.value;
      const curPrev = prevSel.value;

      if (!rels.length) {
        sel.innerHTML = '<option value="">（尚無已編譯版本）</option>';
        prevSel.innerHTML = '<option value="">（無上一版基準）</option>';
      } else {
        sel.innerHTML = rels.map((r) =>
          `<option value="${esc(r.name)}">${esc(r.pack_version)} (${r.total_mb} MB · ${r.file_count} 檔)</option>`
        ).join('');
        prevSel.innerHTML = '<option value="">（不使用微增量／完整檢查）</option>' + rels.map((r) =>
          `<option value="${esc(r.name)}">${esc(r.pack_version)} (${r.total_mb} MB)</option>`
        ).join('');
        if (curVal && rels.some((r) => r.name === curVal)) sel.value = curVal;
        if (curPrev && rels.some((r) => r.name === curPrev)) prevSel.value = curPrev;
        else if (rels.length >= 2) prevSel.value = rels[1].name;
      }

      const r2 = data.r2 || {};
      if (!r2.configured) {
        $('r2RemoteInfo').innerHTML = '<span class="tag tag-red">未偵測到 .env.r2</span> 無法連線 Cloudflare R2';
      } else {
        const liveTxt = r2.live_version ? ` · 線上版本：<b>${esc(r2.live_version)}</b>` : '';
        $('r2RemoteInfo').innerHTML = `<span class="tag tag-green">R2 已設定</span> Bucket: <code>${esc(r2.bucket)}/${esc(r2.prefix)}</code>${liveTxt}`;
      }
    } catch (e) {
      $('r2RemoteInfo').textContent = `載入失敗：${e.message}`;
    }
  }

  function collectPublishPayload(confirmFlag) {
    return {
      release_dir: $('pubReleaseSelect').value,
      prev_release_dir: $('pubPrevSelect').value,
      prefix: 'osm',
      notes: $('pubNotes').value.trim(),
      app_version: $('pubAppVer').value.trim(),
      app_build: Number($('pubAppBuild').value) || 0,
      app_notes: $('pubAppNotes').value.trim(),
      app_download_url: $('pubAppUrl').value.trim(),
      report_endpoint_url: $('pubReportUrl').value.trim(),
      fallback_editor_url: $('pubFallbackUrl').value.trim(),
      confirm: !!confirmFlag,
    };
  }

  async function pollPublishStatus() {
    const st = await apiGet('/api/publish/status');
    $('btnPubStop').disabled = !st.running;
    if (st.running) $('btnPubStart').disabled = true;
    else updatePublishStartButton();

    if (st.started_at) {
      const stateTxt = st.running ? '上傳至 R2 中...' : (st.exit_code === 0 ? '✅ 發布成功' : `❌ 結束 (code=${st.exit_code})`);
      $('pubMeta').textContent = `${stateTxt} | prefix: ${st.prefix} | ${st.release_dir}`;
    }
    if (st.logs && st.logs.length) {
      const el = $('pubLogs');
      el.textContent = st.logs.join('\n');
      el.scrollTop = el.scrollHeight;
    }
    if (st.running) {
      state.pubPollTimer = setTimeout(pollPublishStatus, 1000);
    }
  }

  // ---------------------------------------------------------------------------
  // Search Box (Road + Camera + POI + Coords + IDs)
  // ---------------------------------------------------------------------------
  let searchTimer = null;
  $('searchInput').addEventListener('input', () => {
    const q = $('searchInput').value.trim();
    if (searchTimer) clearTimeout(searchTimer);
    if (!q) {
      $('searchResults').classList.add('hidden');
      return;
    }
    searchTimer = setTimeout(async () => {
      try {
        const res = await apiGet(`/api/search?q=${encodeURIComponent(q)}`);
        const list = res.results || [];
        const dd = $('searchResults');
        if (!list.length) {
          dd.innerHTML = '<div class="search-item"><span class="muted">找不到符合結果</span></div>';
          dd.classList.remove('hidden');
          return;
        }
        dd.innerHTML = list.map((it, i) => `
          <div class="search-item" data-idx="${i}">
            <span>${esc(it.label)}</span>
            <span class="search-tag">${esc(it.type)}</span>
          </div>`).join('');
        dd.classList.remove('hidden');
        dd.querySelectorAll('.search-item').forEach((el) => {
          el.onclick = () => {
            const item = list[Number(el.dataset.idx)];
            dd.classList.add('hidden');
            map.flyTo({ center: [item.lon, item.lat], zoom: item.type === 'poi' || item.type === 'camera' ? 18 : 17.2 });
            if (item.camera_id != null) {
              setTimeout(() => selectCamera(item.camera_id), 400);
            } else if (item.link_id != null) {
              setTimeout(() => selectLink(item.link_id), 420);
            } else if (item.type === 'poi' || item.type === 'coord') {
              if (state.poiMarker) state.poiMarker.remove();
              const mel = document.createElement('div');
              mel.className = 'pin-b';
              mel.textContent = '📍';
              state.poiMarker = new maplibregl.Marker({ element: mel }).setLngLat([item.lon, item.lat]).addTo(map);
              showToast(item.label);
            }
          };
        });
      } catch (e) {
        console.error(e);
      }
    }, 220);
  });

  document.addEventListener('click', (e) => {
    if (!e.target.closest('.search-wrap')) $('searchResults').classList.add('hidden');
    if (!e.target.closest('#mobileLayersPopover') && !e.target.closest('#btnMobileLayers')) {
      $('mobileLayersPopover').classList.add('hidden');
    }
  });

  // ---------------------------------------------------------------------------
  // GPS Locate Button
  // ---------------------------------------------------------------------------
  $('btnGpsLocate').onclick = () => {
    if (!navigator.geolocation) {
      showToast('此瀏覽器不支援 GPS 定位', true);
      return;
    }
    const btn = $('btnGpsLocate');
    btn.classList.add('locating');
    navigator.geolocation.getCurrentPosition(
      (pos) => {
        btn.classList.remove('locating');
        const lon = pos.coords.longitude;
        const lat = pos.coords.latitude;
        if (state.gpsMarker) state.gpsMarker.remove();
        const dot = document.createElement('div');
        dot.className = 'gps-dot';
        state.gpsMarker = new maplibregl.Marker({ element: dot }).setLngLat([lon, lat]).addTo(map);
        map.flyTo({ center: [lon, lat], zoom: 17.5 });
        showToast(`已定位 (${lat.toFixed(5)}, ${lon.toFixed(5)})`);
      },
      (err) => {
        btn.classList.remove('locating');
        showToast(`GPS 定位失敗：${err.message}`, true);
      },
      { enableHighAccuracy: true, timeout: 10000 }
    );
  };

  // ---------------------------------------------------------------------------
  // Mobile Controls Synchronization
  // ---------------------------------------------------------------------------
  function applyBasemap(key) {
    const bm = BASEMAPS[key] || BASEMAPS.esri_dark;
    state.basemap = key;
    $('basemapSelect').value = key;
    if ($('mobileBasemapSelect')) $('mobileBasemapSelect').value = key;
    if (map.getLayer('basemap-layer')) map.removeLayer('basemap-layer');
    if (map.getSource('basemap')) map.removeSource('basemap');
    if (bm.tiles && bm.tiles.length > 0) {
      map.addSource('basemap', {
        type: 'raster',
        tiles: bm.tiles,
        tileSize: 256,
        maxzoom: bm.maxzoom,
        attribution: bm.attribution,
      });
      const beforeId = map.getLayer('roads-casing') ? 'roads-casing' : undefined;
      map.addLayer({ id: 'basemap-layer', type: 'raster', source: 'basemap', paint: { 'raster-opacity': 0.92 } }, beforeId);
    }
  }

  function applyColorMode(mode) {
    state.colorMode = mode;
    $('colorModeSelect').value = mode;
    if ($('mobileColorModeSelect')) $('mobileColorModeSelect').value = mode;
    map.setPaintProperty('roads-fill', 'line-color', getRoadColorExpr(state.colorMode));
    renderLegend(state.colorMode);
  }

  function initMobileControlsSync() {
    $('mobileBasemapSelect').innerHTML = $('basemapSelect').innerHTML;
    $('mobileBasemapSelect').value = $('basemapSelect').value;
    $('mobileColorModeSelect').innerHTML = $('colorModeSelect').innerHTML;
    $('mobileColorModeSelect').value = $('colorModeSelect').value;

    $('mobileBasemapSelect').onchange = (e) => applyBasemap(e.target.value);
    $('mobileColorModeSelect').onchange = (e) => applyColorMode(e.target.value);

    const pairs = [
      ['chkCameras', 'mChkCameras', () => fetchViewport()],
      ['chkSignals', 'mChkSignals', () => fetchViewport()],
      ['chkJunctionGroups', 'mChkJunctionGroups', () => fetchViewport()],
      ['chkArrows', 'mChkArrows', (checked) => map.setLayoutProperty('roads-oneway-arrows', 'visibility', checked ? 'visible' : 'none')],
      ['chkTR', 'mChkTR', () => fetchViewport()],
      ['chkHooks', 'mChkHooks', () => fetchViewport()],
      ['chkNodes', 'mChkNodes', () => fetchViewport()],
      ['chkLegacyGhost', 'mChkLegacyGhost', () => { renderLegend(state.colorMode); fetchDiffViewport(); }],
      ['chkDiffOverlay', 'mChkDiffOverlay', () => { renderLegend(state.colorMode); fetchDiffViewport(); }],
    ];
    for (const [dId, mId, fn] of pairs) {
      $(dId).onchange = (e) => { $(mId).checked = e.target.checked; fn(e.target.checked); };
      $(mId).onchange = (e) => { $(dId).checked = e.target.checked; fn(e.target.checked); };
    }

    $('btnMobileLayers').onclick = (ev) => {
      ev.stopPropagation();
      $('mobileLayersPopover').classList.toggle('hidden');
    };
    $('btnMobileUndo').onclick = () => $('btnUndo').click();
    $('btnMobileLogout').onclick = () => $('btnLogout').click();
  }

  // ---------------------------------------------------------------------------
  // Top Controls, Tabs, Undo, Logout, Build & R2 Events, Keyboard Shortcuts
  // ---------------------------------------------------------------------------
  function switchTab(tab) {
    document.querySelectorAll('.tab-btn').forEach((b) => b.classList.toggle('active', b.dataset.tab === tab));
    document.querySelectorAll('.tab-pane').forEach((p) => p.classList.toggle('active', p.id === `pane-${tab}`));
    if (tab === 'reports') loadReportsList(false);
    if (tab === 'diffs') {
      ensureGhostAndDiffOn(false);
      loadDiffSummary();
      loadDiffList();
    }
    if (tab === 'overrides') loadOverridesList();
    if (tab === 'build') {
      pollBuildStatus();
      pollPublishStatus();
      loadPublishReleases(false);
    }
    if (isMobileLayout() && state.sheetState === 'collapsed') {
      setSheetState('half');
    }
  }

  document.querySelectorAll('.tab-btn').forEach((b) => {
    b.onclick = () => switchTab(b.dataset.tab);
  });

  document.querySelectorAll('.tool-btn').forEach((b) => {
    b.onclick = () => setTool(b.dataset.tool);
  });

  document.querySelectorAll('.filter-btn').forEach((b) => {
    b.onclick = () => {
      document.querySelectorAll('.filter-btn').forEach((x) => x.classList.remove('active'));
      b.classList.add('active');
      state.reportStatusFilter = b.dataset.rstatus;
      loadReportsList(false);
    };
  });

  $('basemapSelect').onchange = (e) => applyBasemap(e.target.value);
  $('colorModeSelect').onchange = (e) => applyColorMode(e.target.value);

  $('btnReloadOverrides').onclick = () => loadOverridesList();
  $('btnReloadReports').onclick = () => loadReportsList(false);
  if ($('btnReloadDiffs')) {
    $('btnReloadDiffs').onclick = () => { loadDiffSummary(); loadDiffList(); fetchDiffViewport(); };
  }
  document.querySelectorAll('.diff-status-btn').forEach((b) => {
    b.onclick = () => {
      document.querySelectorAll('.diff-status-btn').forEach((x) => x.classList.remove('active'));
      b.classList.add('active');
      state.diffStatusFilter = b.dataset.dstatus;
      state.diffOffset = 0;
      loadDiffList();
      scheduleDiffViewportFetch();
    };
  });
  if ($('diffInBboxChk')) {
    $('diffInBboxChk').onchange = (e) => {
      state.diffInBbox = !!e.target.checked;
      state.diffOffset = 0;
      loadDiffList();
    };
  }
  if ($('diffSearchInput')) {
    $('diffSearchInput').addEventListener('input', () => {
      if (state.diffSearchTimer) clearTimeout(state.diffSearchTimer);
      state.diffSearchTimer = setTimeout(() => {
        state.diffQuery = $('diffSearchInput').value.trim();
        state.diffOffset = 0;
        loadDiffList();
      }, 220);
    });
  }
  if ($('btnDiffPrev')) {
    $('btnDiffPrev').onclick = () => {
      state.diffOffset = Math.max(0, state.diffOffset - state.diffLimit);
      loadDiffList();
    };
  }
  if ($('btnDiffNext')) {
    $('btnDiffNext').onclick = () => {
      state.diffOffset += state.diffLimit;
      loadDiffList();
    };
  }
  $('btnSyncReports').onclick = async () => {
    showToast('正在與 Cloudflare R2 雙向同步回報...');
    const res = await apiPost('/api/reports/sync', {});
    if (res.ok) {
      showToast(`同步完成：拉取 ${res.pulled} 筆、推送 ${res.pushed} 筆`);
      loadReportsList(false);
      refreshStatus();
    } else {
      showToast(res.error || 'R2 同步失敗', true);
    }
  };

  $('btnLogout').onclick = async () => {
    await fetch('/api/auth/logout', { method: 'POST' });
    window.location.replace('/login');
  };

  $('btnUndo').onclick = async () => {
    const res = await apiPost('/api/undo', {});
    if (res.ok) {
      showToast(`已復原上一步 (${res.undone_kind})`);
      clearDraftMarkers();
      clearCameraDraftMarkers();
      await fetchViewport();
      await refreshStatus();
      loadOverridesList();
      if (state.selectedLinkId != null) selectLink(state.selectedLinkId);
      if (state.selectedCameraId != null) {
        const chk = await apiGet(`/api/camera/${state.selectedCameraId}`).catch(() => null);
        if (chk && !chk.error) renderCameraInspector(chk);
      }
      if (state.selectedJunctionId != null) {
        const jchk = await apiGet(`/api/junction_group/${state.selectedJunctionId}`).catch(() => null);
        if (jchk && !jchk.error) {
          state.selectedJunctionDetail = jchk;
          showSelectedJunctionVisuals(jchk);
          renderJunctionGroupInspector(jchk);
        } else {
          state.selectedJunctionId = null;
          state.selectedJunctionDetail = null;
          clearSelectedJunctionVisuals();
          $('inspectorBody').innerHTML = '<div class="card"><p class="muted">已復原操作。</p></div>';
        }
      }
    } else {
      showToast(res.error || '無法復原', true);
    }
  };

  $('btnStartBuild').onclick = async () => {
    const res = await apiPost('/api/build/start', {
      version: $('buildVersion').value.trim(),
      only: $('buildOnly').value,
    });
    if (res.ok) {
      showToast(`已啟動圖資編譯 (${res.version})`);
      pollBuildStatus();
    } else {
      showToast(res.error || '啟動失敗', true);
    }
  };
  $('btnStopBuild').onclick = async () => {
    const res = await apiPost('/api/build/stop', {});
    showToast(res.ok ? '已送出中止指令' : (res.error || '中止失敗'), !res.ok);
  };

  $('btnRefreshReleases').onclick = () => loadPublishReleases(true);
  $('pubConfirmChk').onchange = () => updatePublishStartButton();
  $('pubReleaseSelect').onchange = () => {
    state.lastDryRun = null;
    $('pubConfirmChk').checked = false;
    $('pubDryRunBox').classList.add('hidden');
    updatePublishStartButton();
  };

  $('btnPubDryRun').onclick = async () => {
    const btn = $('btnPubDryRun');
    btn.disabled = true;
    btn.textContent = '預覽計算中...';
    $('pubDryRunBox').classList.add('hidden');
    try {
      const res = await apiPost('/api/publish/dry_run', collectPublishPayload(false));
      if (res.logs) $('pubLogs').textContent = res.logs;
      if (!res.ok) {
        state.lastDryRun = null;
        showToast(res.error || 'Dry-run 失敗', true);
        updatePublishStartButton();
        return;
      }
      const s = res.summary || {};
      state.lastDryRun = s;
      const pct = Math.min(100, Math.round(((s.projected_gb || 0) / (s.cap_gb || 8.5)) * 100));
      const box = $('pubDryRunBox');
      box.className = `dryrun-box${s.exceeds_cap ? ' blocked' : ''}`;
      box.innerHTML = `
        <div style="display:flex;justify-content:space-between;align-items:center;">
          <strong>${s.exceeds_cap ? '⛔ 超過容量上限' : '✅ Dry-run 預覽通過'}</strong>
          <span class="tag ${s.exceeds_cap ? 'tag-red' : 'tag-green'}">${s.projected_gb} / ${s.cap_gb} GB</span>
        </div>
        <div class="cap-track"><div class="cap-fill ${pct > 85 ? 'warn' : ''}" style="width:${pct}%"></div></div>
        <div class="muted">
          目標：<code>${esc(s.bucket)}/${esc(s.prefix)}</code> · 線上 <b>${esc(s.live_version || '(初次)')}</b> → 新版 <b>${esc(s.target_version)}</b><br/>
          將上傳 ${(s.uploads || []).length} 檔（共 ${((s.upload_total_bytes || 0) / 1048576).toFixed(2)} MB）· 略過 ${(s.skips || []).length} 檔 · 自動清理 ${(s.pruned || []).length} 舊 delta
        </div>
        <div class="muted" style="margin-top:4px;">
          上傳清單：${(s.uploads || []).map((u) => `<code>${esc(u.key)}</code> (${(u.size / 1048576).toFixed(2)}MB)`).join('、') || '無'}
        </div>`;
      updatePublishStartButton();
      showToast('Dry-run 預覽完成（未寫入 R2）');
    } catch (e) {
      showToast(`Dry-run 錯誤：${e.message}`, true);
    } finally {
      btn.disabled = false;
      btn.textContent = '🔍 Dry-run 預覽';
    }
  };

  $('btnPubStart').onclick = async () => {
    if (!state.lastDryRun || !$('pubConfirmChk').checked) return;
    if (!confirm(`確定要將版本「${state.lastDryRun.target_version}」發布至正式 Cloudflare R2 (${state.lastDryRun.bucket}/${state.lastDryRun.prefix}) 嗎？`)) return;
    const res = await apiPost('/api/publish/start', collectPublishPayload(true));
    if (res.ok) {
      showToast('已啟動 Cloudflare R2 發布作業');
      pollPublishStatus();
    } else {
      showToast(res.error || '啟動發布失敗', true);
    }
  };

  $('btnPubStop').onclick = async () => {
    const res = await apiPost('/api/publish/stop', {});
    showToast(res.ok ? '已中止發布' : (res.error || '中止失敗'), !res.ok);
  };

  // ---------------------------------------------------------------------------
  // Smooth RAF W/A/S/D & Arrow Map Panning + Number Tool Hotkeys (1-9, 0)
  // ---------------------------------------------------------------------------
  const PAN_KEY_SET = new Set(['w', 'a', 's', 'd', 'arrowup', 'arrowdown', 'arrowleft', 'arrowright']);
  const activePanKeys = new Set();
  let panShiftHeld = false;
  let panLastTs = 0;

  function isTypingTarget(target) {
    if (!target) return false;
    const tag = target.tagName;
    if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return true;
    if (target.isContentEditable) return true;
    if (typeof target.closest === 'function' && target.closest('[contenteditable="true"]')) return true;
    return false;
  }

  function stopPanLoop(triggerFetch) {
    if (panRafId != null) {
      cancelAnimationFrame(panRafId);
      panRafId = null;
      panLastTs = 0;
      if (triggerFetch) {
        scheduleViewportFetch();
        scheduleDiffViewportFetch();
      }
    }
    activePanKeys.clear();
    panShiftHeld = false;
  }

  function panLoopStep(ts) {
    if (!activePanKeys.size) {
      panRafId = null;
      panLastTs = 0;
      scheduleViewportFetch();
      scheduleDiffViewportFetch();
      return;
    }
    const dt = panLastTs ? Math.min(0.05, (ts - panLastTs) / 1000) : (1 / 60);
    panLastTs = ts;
    let vx = 0;
    let vy = 0;
    if (activePanKeys.has('w') || activePanKeys.has('arrowup')) vy -= 1;
    if (activePanKeys.has('s') || activePanKeys.has('arrowdown')) vy += 1;
    if (activePanKeys.has('a') || activePanKeys.has('arrowleft')) vx -= 1;
    if (activePanKeys.has('d') || activePanKeys.has('arrowright')) vx += 1;
    if (vx !== 0 || vy !== 0) {
      const len = Math.hypot(vx, vy);
      const speedPxPerSec = panShiftHeld ? 1280 : 540;
      map.panBy([(vx / len) * speedPxPerSec * dt, (vy / len) * speedPxPerSec * dt], { animate: false });
    }
    panRafId = requestAnimationFrame(panLoopStep);
  }

  document.addEventListener('keydown', (e) => {
    if (e.key === 'F11' && window.pywebview && window.pywebview.api) {
      e.preventDefault();
      window.pywebview.api.toggle_fullscreen();
      return;
    }
    if (isTypingTarget(e.target)) return;
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'z') {
      e.preventDefault();
      if (!$('btnUndo').disabled) $('btnUndo').click();
      return;
    }
    if (e.key === 'Alt') {
      state.altPressed = true;
      return;
    }
    if (e.ctrlKey || e.metaKey || e.altKey) return;

    const k = e.key.toLowerCase();
    if (k === 'shift') {
      panShiftHeld = true;
      return;
    }
    if (PAN_KEY_SET.has(k)) {
      e.preventDefault();
      panShiftHeld = !!e.shiftKey;
      activePanKeys.add(k);
      if (panRafId == null) {
        panLastTs = 0;
        panRafId = requestAnimationFrame(panLoopStep);
      }
      return;
    }

    const digitKeyMap = {
      '1': 'select',
      '2': 'camera',
      '3': 'edit_geom',
      '4': 'draw_road',
      '5': 'split',
      '6': 'flip_oneway',
      '7': 'turn_restriction',
      '8': 'two_stage',
      '9': 'merge_nodes',
      'j': 'junction_group',
      '0': 'route_test',
    };
    if (digitKeyMap[k]) {
      e.preventDefault();
      setTool(digitKeyMap[k]);
    } else if (k === 'escape') {
      state.drawCoords = [];
      state.newCamDraft = null;
      state.jgRelocateMode = false;
      resetTRState();
      clearDraftMarkers();
      clearCameraDraftMarkers();
      clearMergeSelection();
      clearJGDraft();
      setTool('select');
    }
  });

  document.addEventListener('keyup', (e) => {
    const k = e.key.toLowerCase();
    if (k === 'alt') {
      state.altPressed = false;
      return;
    }
    if (k === 'shift') {
      panShiftHeld = false;
      return;
    }
    if (PAN_KEY_SET.has(k)) {
      panShiftHeld = !!e.shiftKey;
      activePanKeys.delete(k);
      if (!activePanKeys.size && panRafId != null) {
        cancelAnimationFrame(panRafId);
        panRafId = null;
        panLastTs = 0;
        scheduleViewportFetch();
        scheduleDiffViewportFetch();
      }
    }
  });

  window.addEventListener('blur', () => {
    state.altPressed = false;
    stopPanLoop(true);
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) stopPanLoop(false);
  });

  // ---------------------------------------------------------------------------
  // Native Windows Desktop Bridge (pywebview / WebView2)
  // ---------------------------------------------------------------------------
  function initDesktopBridge() {
    if (!(window.pywebview && window.pywebview.api)) return;
    $('desktopActions').classList.remove('hidden');
    $('btnRevealOverrides').classList.remove('hidden');
    $('btnRevealBuild').classList.remove('hidden');

    $('btnPickGpkg').onclick = async () => {
      const res = await window.pywebview.api.pick_gpkg_file();
      if (res && res.ok) {
        showToast(`已切換主圖資：${res.gpkg_path}`);
        state.selectedLinkId = null;
        state.selectedLinkDetail = null;
        state.indexReady = false;
        pollStatusAndInit();
      } else if (res && !res.cancelled && res.error) {
        showToast(res.error, true);
      }
    };

    $('btnExportQgis').onclick = async () => {
      const b = map.getBounds();
      showToast('請選擇 QGIS GeoPackage 儲存位置...');
      const res = await window.pywebview.api.export_viewport_qgis(
        b.getWest(), b.getSouth(), b.getEast(), b.getNorth()
      );
      if (res && res.ok) {
        showToast(`已匯出目前畫面至 QGIS 檔：${res.path}`);
        window.pywebview.api.reveal_path(res.path);
      } else if (res && !res.cancelled && res.error) {
        showToast(`匯出失敗：${res.error}`, true);
      }
    };

    $('btnRevealOverrides').onclick = () => window.pywebview.api.reveal_path('overrides');
    $('btnRevealBuild').onclick = () => window.pywebview.api.reveal_path('build_out');
  }

  window.addEventListener('pywebviewready', initDesktopBridge);
  if (window.pywebview && window.pywebview.api) initDesktopBridge();
})();

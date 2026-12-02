<template>
  <div class="ha-page">
    <el-breadcrumb separator-class="el-icon-arrow-right">
      <el-breadcrumb-item :to="{ path: '/home' }">首页</el-breadcrumb-item>
      <el-breadcrumb-item>系统管理</el-breadcrumb-item>
      <el-breadcrumb-item>高可用演练</el-breadcrumb-item>
    </el-breadcrumb>

    <section class="ha-hero">
      <div class="hero-copy">
        <span class="hero-kicker">OPENGAUSS · PRIMARY / STANDBY</span>
        <h1>高可用演练</h1>
        <p>
          两节点主备，支持自动切换；本页是手工演练入口。
          点击「执行主库故障演练」后，服务器会真实停止
          <code>192.168.0.197</code> 的 gaussdb，再由本机备库执行
          <code>gs_ctl failover</code> 升为主库。
        </p>
      </div>
      <div class="hero-actions">
        <el-button size="small" icon="el-icon-refresh" :loading="loading" @click="loadAll">
          刷新状态
        </el-button>
        <el-button
          type="danger"
          icon="el-icon-warning-outline"
          :disabled="!canRun"
          :loading="starting"
          @click="openConfirm">
          执行主库故障演练
        </el-button>
      </div>
    </section>

    <div v-if="status.mode !== 'normal'" class="ha-banner" :class="status.mode === 'post-failover' ? 'is-done' : 'is-warn'">
      <i :class="status.mode === 'post-failover' ? 'el-icon-circle-check' : 'el-icon-warning-outline'"></i>
      <div>
        <strong>{{ modeTitle }}</strong>
        <p>{{ modeHint }}</p>
      </div>
    </div>

    <section class="ha-topology" :class="{ swap: status.localRole === 'Standby' && status.remoteRole === 'Primary' }">
      <article class="ha-node" :class="nodeClass(status.localRole)">
        <div class="node-top">
          <span class="role-badge">{{ roleLabel(status.localRole) }}</span>
          <span class="node-dot" :class="dotClass(status.localRole)"></span>
        </div>
        <h2>应用服务器 · 本机</h2>
        <p class="node-ip">{{ status.localHost || '192.168.0.237' }}</p>
        <div class="node-lines">
          <span>数据库：{{ dbLabel(status.localDbState, status.localRole) }}</span>
          <span>站点：Nginx / book-backend</span>
          <span>角色：{{ roleLabel(status.localRole) }}</span>
        </div>
        <div class="node-foot">
          <span class="node-tag">业务入口</span>
          <span class="node-tag">{{ status.localRole === 'Primary' ? '新主库' : '备库' }}</span>
        </div>
      </article>

      <div class="ha-link" :class="{ active: syncOk, broken: !syncOk }">
        <span class="link-title">流复制</span>
        <div class="link-track"><i></i></div>
        <strong class="link-percent">{{ status.syncPercent || '—' }}</strong>
        <span class="link-state">{{ syncLabel(status.syncState) }}</span>
        <span class="link-peer">对端 {{ syncLabel(status.peerState) }}</span>
      </div>

      <article class="ha-node" :class="nodeClass(status.remoteRole)">
        <div class="node-top">
          <span class="role-badge">{{ roleLabel(status.remoteRole) }}</span>
          <span class="node-dot" :class="dotClass(status.remoteRole)"></span>
        </div>
        <h2>数据库服务器</h2>
        <p class="node-ip">{{ status.remoteHost || '192.168.0.197' }}</p>
        <div class="node-lines">
          <span>数据库：{{ dbLabel(status.remoteDbState, status.remoteRole) }}</span>
          <span>SSH：{{ status.remoteReachable ? '可达' : '不可达' }}</span>
          <span>角色：{{ roleLabel(status.remoteRole) }}</span>
        </div>
        <div class="node-foot">
          <span class="node-tag">初始主库</span>
          <span class="node-tag" :class="{ danger: isDown(status.remoteRole) }">
            {{ isDown(status.remoteRole) ? '已停止' : '运行中' }}
          </span>
        </div>
      </article>
    </section>

    <section class="ha-bottom">
      <div class="ha-steps">
        <div class="steps-head">
          <h2>切换步骤</h2>
          <span class="run-state" :class="{ running: status.running }">
            {{ status.running ? '演练进行中' : (logResult ? '已结束' : '待命') }}
          </span>
        </div>
        <div v-for="(step, index) in steps" :key="step.title" class="ha-step" :class="step.state">
          <span class="step-index">{{ index + 1 }}</span>
          <div class="step-copy">
            <strong>{{ step.title }}</strong>
            <p>{{ step.desc }}</p>
          </div>
          <span class="step-mark">
            <i v-if="step.state === 'done'" class="el-icon-check"></i>
            <i v-else-if="step.state === 'fail'" class="el-icon-close"></i>
            <i v-else-if="step.state === 'active'" class="el-icon-loading"></i>
            <i v-else class="el-icon-more"></i>
          </span>
        </div>
        <p class="steps-note">
          真实执行 <code>gs_ctl stop</code> 与 <code>gs_ctl failover</code>；
          不重启 Java 后端，不修改公网 IP。
        </p>
      </div>

      <div class="ha-terminal">
        <div class="terminal-head">
          <span><i class="el-icon-monitor"></i> 切换日志</span>
          <span class="terminal-state">{{ logResult ? logResult : (status.running ? 'LIVE' : 'IDLE') }}</span>
        </div>
        <div ref="terminal" class="terminal-body">
          <div v-if="!logLines.length" class="terminal-empty">
            等待操作。点击「执行主库故障演练」后，这里会实时输出服务器命令结果。
          </div>
          <div v-for="(line, index) in logLines" :key="index" class="log-line" :class="lineClass(line)">
            {{ line }}
          </div>
        </div>
        <div class="terminal-foot">
          <span>最后更新：{{ status.timestamp || '—' }}</span>
          <span>日志文件：/opt/book-app/ha-demo/failover.log</span>
        </div>
      </div>
    </section>

    <p class="ha-footnote">
      说明：这是课程演示用的两节点主备，支持自动切换；本页是手工演练入口，
      不是生产级 HA。生产环境应使用 openGauss CM/DCF、VIP 或 ELB，
      并配置应用层双机。
    </p>

    <el-dialog
      title="确认执行主库故障演练"
      :visible.sync="confirmVisible"
      width="540px"
      :close-on-click-modal="false">
      <div class="confirm-body">
        <p>页面将真实执行以下操作：</p>
        <ol>
          <li>SSH 到 <code>192.168.0.197</code>，停止主库 gaussdb；</li>
          <li>在 <code>192.168.0.237</code> 执行 <code>gs_ctl failover</code>；</li>
          <li>等待本机升为 Primary，并做一次事务内写入 + 回滚验证。</li>
        </ol>
        <p class="confirm-warn">
          切换瞬间个别请求可能短暂失败；网站公网 IP 不变，后端不会重启。
        </p>
        <el-input
          v-model="confirmText"
          placeholder="请输入 FAILOVER 确认"
          spellcheck="false"
          @keyup.enter.native="startFailover" />
      </div>
      <span slot="footer">
        <el-button @click="confirmVisible = false">取消</el-button>
        <el-button
          type="danger"
          :disabled="confirmText !== 'FAILOVER'"
          :loading="starting"
          @click="startFailover">
          确认切换
        </el-button>
      </span>
    </el-dialog>
  </div>
</template>

<script>
export default {
  data() {
    return {
      status: {
        localHost: '192.168.0.237',
        remoteHost: '192.168.0.197',
        localRole: 'Unknown',
        localDbState: 'Unknown',
        remoteRole: 'Unknown',
        remoteDbState: 'Unknown',
        remoteReachable: false,
        syncPercent: '',
        syncState: '',
        peerState: '',
        mode: 'unknown',
        canFailover: false,
        running: false,
        timestamp: ''
      },
      logLines: [],
      logResult: null,
      loading: false,
      starting: false,
      polling: false,
      confirmVisible: false,
      confirmText: '',
      timer: null,
      errorShown: false
    };
  },
  computed: {
    canRun() {
      return this.status.mode === 'normal'
        && this.status.canFailover
        && !this.status.running
        && !this.starting;
    },
    syncOk() {
      return this.status.syncPercent === '100%' && this.status.peerState === 'Normal';
    },
    modeTitle() {
      if (this.status.mode === 'post-failover') return '已完成切换';
      if (this.status.mode === 'normal') return '主备正常';
      return '当前状态不满足演练条件';
    },
    modeHint() {
      if (this.status.mode === 'post-failover') {
        return '原主库 192.168.0.197 已停止，当前主库为 192.168.0.237。本次不提供页面重置，恢复环境请使用服务器脚本。';
      }
      if (this.status.mode === 'normal') {
        return '复制进度 100%，可以开始演练。';
      }
      return '请检查两台 ECS 的 gaussdb、SSH 隧道和复制状态，或使用服务器脚本恢复初始主备。';
    },
    steps() {
      const text = this.logLines.join('\n');
      const failed = this.logResult && this.logResult.indexOf('FAILED') === 0;
      const success = this.logResult && this.logResult.indexOf('SUCCESS') === 0;
      const stopSeen = text.indexOf('STEP 1/4') >= 0;
      const promoteSeen = text.indexOf('STEP 2/4') >= 0;
      const probeSeen = text.indexOf('STEP 3/4') >= 0;
      const remoteDown = this.isDown(this.status.remoteRole);
      const localPrimary = this.status.localRole === 'Primary';
      return [
        {
          title: '预检主备状态',
          desc: '确认本机 Standby、远端 Primary、复制进度 100%。',
          state: this.status.mode === 'normal' || this.status.mode === 'post-failover' ? 'done' : 'pending'
        },
        {
          title: '停止主库 gaussdb',
          desc: 'SSH 到 192.168.0.197 执行 gs_ctl stop -m fast。',
          state: failed && stopSeen && !remoteDown ? 'fail' : (remoteDown ? 'done' : (stopSeen ? 'active' : 'pending'))
        },
        {
          title: '备库命令升主',
          desc: '本机执行 gs_ctl failover，等待 local_role 变为 Primary。',
          state: failed && promoteSeen && !localPrimary ? 'fail' : (localPrimary ? 'done' : (promoteSeen ? 'active' : 'pending'))
        },
        {
          title: '读写验证',
          desc: '使用 book_app 在事务内 INSERT，再 ROLLBACK。',
          state: success ? 'done' : (failed && probeSeen ? 'fail' : (probeSeen ? 'active' : 'pending'))
        }
      ];
    }
  },
  methods: {
    async loadStatus() {
      try {
        const { data: res } = await this.$http.get('/system/ha/status');
        if (res.code === 200 && res.data) {
          this.status = res.data;
          this.errorShown = false;
          if (this.status.mode === 'post-failover') {
            this.starting = false;
          }
        } else if (!this.errorShown) {
          this.errorShown = true;
          this.$message.error(res.msg || 'HA 状态加载失败');
        }
      } catch (e) {
        if (!this.errorShown) {
          this.errorShown = true;
          this.$message.error('HA 状态加载失败，请检查后端服务');
        }
      }
    },
    async loadLog() {
      try {
        const { data: res } = await this.$http.get('/system/ha/log');
        if (res.code === 200 && res.data) {
          this.logLines = res.data.lines || [];
          this.logResult = res.data.result || null;
          if (this.logResult) {
            this.starting = false;
          }
          this.scrollTerminal();
        }
      } catch (e) {
        // 状态接口已经负责提示，日志接口失败不重复弹窗
      }
    },
    async loadAll() {
      this.loading = true;
      try {
        await Promise.all([this.loadStatus(), this.loadLog()]);
      } finally {
        this.loading = false;
      }
    },
    openConfirm() {
      if (!this.canRun) {
        return this.$message.warning('当前不满足切换条件，请先查看上方状态');
      }
      this.confirmText = '';
      this.confirmVisible = true;
    },
    async startFailover() {
      if (this.confirmText !== 'FAILOVER') {
        return;
      }
      this.starting = true;
      try {
        const { data: res } = await this.$http.post('/system/ha/failover', {
          confirm: this.confirmText
        });
        if (res.code !== 200) {
          this.starting = false;
          return this.$message.error(res.msg || '切换启动失败');
        }
        this.confirmVisible = false;
        this.logLines = [];
        this.logResult = null;
        this.$message.success('切换已启动，请观察实时日志');
        await this.loadStatus();
        await this.loadLog();
      } catch (e) {
        this.starting = false;
        this.$message.error('切换启动失败，请查看服务器日志');
      }
    },
    scrollTerminal() {
      this.$nextTick(() => {
        const el = this.$refs.terminal;
        if (el) {
          el.scrollTop = el.scrollHeight;
        }
      });
    },
    roleLabel(role) {
      const map = {
        Primary: '主库',
        Standby: '备库',
        Stopped: '已停止',
        Unreachable: '不可达',
        Unknown: '未知'
      };
      return map[role] || role || '未知';
    },
    dbLabel(state, role) {
      if (this.isDown(role)) return '已停止';
      const map = {
        Normal: '正常',
        Starting: '启动中',
        Unknown: '未知',
        Stopped: '已停止'
      };
      return map[state] || state || '未知';
    },
    syncLabel(state) {
      const map = {
        Async: '异步',
        Sync: '同步',
        Normal: '正常',
        Streaming: '流复制中',
        Disconnected: '已断开',
        Stopped: '已停止',
        Unreachable: '不可达'
      };
      return map[state] || state || '—';
    },
    isDown(role) {
      return role === 'Stopped' || role === 'Unreachable';
    },
    nodeClass(role) {
      if (role === 'Primary') return 'is-primary';
      if (role === 'Standby') return 'is-standby';
      if (this.isDown(role)) return 'is-down';
      return 'is-unknown';
    },
    dotClass(role) {
      if (role === 'Primary') return 'dot-primary';
      if (role === 'Standby') return 'dot-standby';
      if (this.isDown(role)) return 'dot-down';
      return 'dot-unknown';
    },
    lineClass(line) {
      if (line.indexOf('RESULT=SUCCESS') >= 0 || line.indexOf('READ_WRITE_OK') >= 0) return 'log-success';
      if (line.indexOf('RESULT=FAILED') >= 0 || line.indexOf('ERROR') >= 0) return 'log-error';
      if (line.indexOf('STEP ') >= 0) return 'log-step';
      if (line.indexOf('gs_ctl') >= 0) return 'log-cmd';
      return '';
    }
  },
  created() {
    this.loadAll();
    this.timer = setInterval(() => {
      if (this.polling) return;
      this.polling = true;
      Promise.all([this.loadStatus(), this.loadLog()]).finally(() => {
        this.polling = false;
      });
    }, 2500);
  },
  beforeDestroy() {
    if (this.timer) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }
};
</script>

<style lang="less" scoped>
.ha-page {
  color: var(--ink);
}

.ha-hero {
  display: flex;
  align-items: flex-end;
  justify-content: space-between;
  gap: 24px;
  margin: 18px 0 20px;
  padding: 24px 26px;
  background:
    linear-gradient(135deg, rgba(176, 138, 74, 0.12), transparent 58%),
    var(--paper-2);
  border: 1px solid var(--line);
  position: relative;
  overflow: hidden;
}

.ha-hero::after {
  content: "高";
  position: absolute;
  right: 18px;
  bottom: -26px;
  color: rgba(163, 59, 43, 0.06);
  font-family: var(--kai);
  font-size: 132px;
  line-height: 1;
  pointer-events: none;
}

.hero-kicker {
  display: block;
  margin-bottom: 8px;
  color: var(--gold);
  font-size: 10px;
  letter-spacing: 0.28em;
}

.hero-copy h1 {
  margin: 0 0 8px;
  color: var(--ink);
  font-family: var(--serif);
  font-size: 28px;
  font-weight: 600;
  letter-spacing: 0.12em;
}

.hero-copy p {
  max-width: 760px;
  margin: 0;
  color: var(--ink-2);
  font-size: 13px;
  line-height: 1.9;
}

.hero-copy code,
.confirm-body code,
.steps-note code {
  padding: 1px 5px;
  color: var(--cinnabar);
  font-family: Consolas, "Courier New", monospace;
  font-size: 12px;
  background: rgba(163, 59, 43, 0.06);
  border: 1px solid rgba(163, 59, 43, 0.14);
}

.hero-actions {
  position: relative;
  z-index: 1;
  display: flex;
  flex: 0 0 auto;
  flex-direction: column;
  gap: 10px;
}

.ha-banner {
  display: flex;
  align-items: flex-start;
  gap: 12px;
  margin-bottom: 18px;
  padding: 14px 18px;
  border: 1px solid var(--line);
  background: rgba(239, 231, 216, 0.55);
}

.ha-banner i {
  margin-top: 2px;
  font-size: 20px;
}

.ha-banner strong {
  display: block;
  margin-bottom: 4px;
  font-family: var(--serif);
  font-size: 14px;
  letter-spacing: 0.08em;
}

.ha-banner p {
  margin: 0;
  color: var(--ink-2);
  font-size: 12px;
  line-height: 1.8;
}

.ha-banner.is-warn {
  border-color: rgba(163, 59, 43, 0.45);
  background: rgba(163, 59, 43, 0.06);
}

.ha-banner.is-warn i,
.ha-banner.is-warn strong {
  color: var(--cinnabar);
}

.ha-banner.is-done {
  border-color: rgba(126, 154, 131, 0.55);
  background: rgba(126, 154, 131, 0.1);
}

.ha-banner.is-done i,
.ha-banner.is-done strong {
  color: var(--dai);
}

.ha-topology {
  display: grid;
  grid-template-columns: minmax(0, 1fr) 150px minmax(0, 1fr);
  align-items: stretch;
  gap: 12px;
  margin-bottom: 20px;
}

/* 远端 .197 是 Primary 时，把数据库卡片交换到左侧：
   视觉上始终 Primary 在左、Standby 在右。 */
.ha-topology.swap .ha-node:first-child {
  grid-column: 3;
  grid-row: 1;
}

.ha-topology.swap .ha-link {
  grid-column: 2;
  grid-row: 1;
}

.ha-topology.swap .ha-node:last-child {
  grid-column: 1;
  grid-row: 1;
}

.ha-node {
  position: relative;
  padding: 20px;
  background: var(--paper-2);
  border: 1px solid var(--line);
  transition: border-color 0.2s ease, box-shadow 0.2s ease, transform 0.2s ease;
}

.ha-node::before {
  content: "";
  position: absolute;
  top: 0;
  left: 0;
  width: 4px;
  height: 100%;
  background: var(--line-strong);
}

.ha-node.is-primary {
  border-color: rgba(163, 59, 43, 0.45);
  box-shadow: 0 12px 28px rgba(163, 59, 43, 0.08);
}

.ha-node.is-primary::before {
  background: var(--cinnabar);
}

.ha-node.is-standby::before {
  background: var(--dai);
}

.ha-node.is-down {
  background: rgba(239, 231, 216, 0.45);
  border-style: dashed;
  opacity: 0.85;
}

.ha-node.is-down::before {
  background: var(--ink-3);
}

.node-top {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-bottom: 10px;
}

.role-badge {
  padding: 3px 9px;
  color: var(--ink-2);
  font-family: var(--serif);
  font-size: 11px;
  letter-spacing: 0.14em;
  border: 1px solid var(--line-strong);
}

.is-primary .role-badge {
  color: var(--cinnabar);
  border-color: rgba(163, 59, 43, 0.5);
  background: rgba(163, 59, 43, 0.06);
}

.is-standby .role-badge {
  color: var(--dai);
  border-color: rgba(47, 79, 73, 0.4);
  background: rgba(47, 79, 73, 0.06);
}

.is-down .role-badge {
  color: var(--ink-3);
  border-color: var(--line);
}

.node-dot {
  width: 9px;
  height: 9px;
  border-radius: 50%;
  background: var(--ink-3);
}

.dot-primary {
  background: var(--cinnabar);
  box-shadow: 0 0 0 4px rgba(163, 59, 43, 0.14);
  animation: ha-pulse 1.8s ease-in-out infinite;
}

.dot-standby {
  background: var(--bamboo);
  box-shadow: 0 0 0 4px rgba(126, 154, 131, 0.14);
}

.dot-down {
  background: var(--ink-3);
  opacity: 0.5;
}

.ha-node h2 {
  margin: 0 0 4px;
  font-family: var(--serif);
  font-size: 17px;
  font-weight: 600;
  letter-spacing: 0.08em;
}

.node-ip {
  margin: 0 0 14px;
  color: var(--cinnabar);
  font-family: Consolas, "Courier New", monospace;
  font-size: 13px;
  letter-spacing: 0.06em;
}

.is-down .node-ip {
  color: var(--ink-3);
}

.node-lines {
  display: flex;
  flex-direction: column;
  gap: 6px;
  color: var(--ink-2);
  font-size: 12px;
  line-height: 1.6;
}

.node-foot {
  display: flex;
  gap: 8px;
  margin-top: 16px;
  padding-top: 12px;
  border-top: 1px solid var(--line);
}

.node-tag {
  padding: 2px 7px;
  color: var(--ink-3);
  font-size: 10px;
  letter-spacing: 0.08em;
  border: 1px solid var(--line);
}

.node-tag.danger {
  color: var(--cinnabar);
  border-color: rgba(163, 59, 43, 0.4);
  background: rgba(163, 59, 43, 0.05);
}

.ha-link {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 5px;
  color: var(--ink-3);
}

.link-title {
  font-family: var(--serif);
  font-size: 11px;
  letter-spacing: 0.18em;
}

.link-track {
  position: relative;
  width: 100%;
  height: 1px;
  margin: 4px 0;
  background: var(--line-strong);
}

.link-track::after {
  content: "";
  position: absolute;
  top: -4px;
  right: 0;
  border-top: 4px solid transparent;
  border-bottom: 4px solid transparent;
  border-left: 7px solid var(--line-strong);
}

.link-track i {
  position: absolute;
  top: -2px;
  left: 0;
  width: 26px;
  height: 5px;
  background: var(--gold);
  opacity: 0;
}

.ha-link.active .link-track {
  background: rgba(126, 154, 131, 0.6);
}

.ha-link.active .link-track::after {
  border-left-color: rgba(126, 154, 131, 0.8);
}

.ha-link.active .link-track i {
  opacity: 1;
  animation: ha-flow 2.2s linear infinite;
}


.ha-link.broken .link-track {
  background: repeating-linear-gradient(90deg, var(--line-strong) 0, var(--line-strong) 5px, transparent 5px, transparent 11px);
}

.link-percent {
  color: var(--dai);
  font-family: var(--serif);
  font-size: 20px;
  font-weight: 500;
}

.ha-link.broken .link-percent {
  color: var(--ink-3);
}

.link-state,
.link-peer {
  font-size: 10px;
  letter-spacing: 0.08em;
}

.ha-bottom {
  display: grid;
  grid-template-columns: minmax(0, 0.9fr) minmax(0, 1.1fr);
  gap: 16px;
}

.ha-steps,
.ha-terminal {
  min-width: 0;
  background: var(--paper-2);
  border: 1px solid var(--line);
}

.ha-steps {
  padding: 18px 20px;
}

.steps-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-bottom: 14px;
}

.steps-head h2 {
  margin: 0;
  font-family: var(--serif);
  font-size: 15px;
  font-weight: 600;
  letter-spacing: 0.12em;
}

.run-state {
  color: var(--ink-3);
  font-size: 10px;
  letter-spacing: 0.12em;
}

.run-state.running {
  color: var(--cinnabar);
}

.ha-step {
  display: flex;
  align-items: flex-start;
  gap: 12px;
  padding: 10px 0;
  border-top: 1px solid rgba(217, 205, 184, 0.6);
}

.step-index {
  flex: 0 0 auto;
  width: 22px;
  height: 22px;
  display: flex;
  align-items: center;
  justify-content: center;
  color: var(--ink-3);
  font-family: var(--serif);
  font-size: 11px;
  border: 1px solid var(--line-strong);
  border-radius: 50%;
}

.ha-step.done .step-index {
  color: var(--paper-2);
  background: var(--dai);
  border-color: var(--dai);
}

.ha-step.active .step-index {
  color: var(--cinnabar);
  border-color: var(--cinnabar);
}

.ha-step.fail .step-index {
  color: var(--paper-2);
  background: var(--cinnabar);
  border-color: var(--cinnabar);
}

.step-copy {
  flex: 1;
  min-width: 0;
}

.step-copy strong {
  display: block;
  color: var(--ink);
  font-family: var(--serif);
  font-size: 13px;
  font-weight: 600;
  letter-spacing: 0.06em;
}

.step-copy p {
  margin: 3px 0 0;
  color: var(--ink-3);
  font-size: 11px;
  line-height: 1.7;
}

.ha-step.active .step-copy strong,
.ha-step.done .step-copy strong {
  color: var(--cinnabar);
}

.step-mark {
  flex: 0 0 auto;
  color: var(--line-strong);
  font-size: 13px;
}

.ha-step.done .step-mark {
  color: var(--dai);
}

.ha-step.active .step-mark {
  color: var(--cinnabar);
}

.ha-step.fail .step-mark {
  color: var(--cinnabar);
}

.steps-note {
  margin: 12px 0 0;
  padding-top: 12px;
  color: var(--ink-3);
  font-size: 11px;
  line-height: 1.8;
  border-top: 1px dashed var(--line);
}

.ha-terminal {
  display: flex;
  flex-direction: column;
  overflow: hidden;
  background: #1d211d;
  border-color: #2f3630;
}

.terminal-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 10px 14px;
  color: #c9c2b2;
  font-size: 11px;
  letter-spacing: 0.1em;
  background: #242a24;
  border-bottom: 1px solid #343c34;
}

.terminal-head i {
  margin-right: 6px;
  color: #b08a4a;
}

.terminal-state {
  color: #8a8f86;
  font-family: Consolas, "Courier New", monospace;
  letter-spacing: 0.16em;
}

.terminal-body {
  flex: 1;
  min-height: 260px;
  max-height: 360px;
  overflow: auto;
  padding: 12px 14px;
  font-family: Consolas, "Courier New", monospace;
  font-size: 11px;
  line-height: 1.8;
  color: #d8d2c4;
}

.terminal-empty {
  padding: 34px 10px;
  color: #7f877c;
  text-align: center;
  line-height: 2;
}

.log-line {
  white-space: pre-wrap;
  word-break: break-all;
}

.log-step {
  color: #e0b86a;
}

.log-cmd {
  color: #9fc3a7;
}

.log-success {
  color: #8fce9b;
}

.log-error {
  color: #e58b7d;
}

.terminal-foot {
  display: flex;
  justify-content: space-between;
  gap: 12px;
  padding: 8px 14px;
  color: #7f877c;
  font-size: 10px;
  border-top: 1px solid #343c34;
}

.ha-footnote {
  margin: 18px 0 0;
  color: var(--ink-3);
  font-size: 11px;
  line-height: 1.8;
}

.confirm-body p {
  margin: 0 0 10px;
  color: var(--ink-2);
  font-size: 13px;
  line-height: 1.8;
}

.confirm-body ol {
  margin: 0 0 12px;
  padding-left: 20px;
  color: var(--ink-2);
  font-size: 13px;
  line-height: 2;
}

.confirm-warn {
  padding: 10px 12px;
  color: var(--cinnabar) !important;
  background: rgba(163, 59, 43, 0.06);
  border: 1px solid rgba(163, 59, 43, 0.2);
}

@keyframes ha-pulse {
  0%, 100% { box-shadow: 0 0 0 3px rgba(163, 59, 43, 0.12); }
  50% { box-shadow: 0 0 0 6px rgba(163, 59, 43, 0.02); }
}

@keyframes ha-flow {
  0% { left: 0; }
  100% { left: calc(100% - 26px); }
}

@media (max-width: 980px) {
  .ha-topology {
    grid-template-columns: 1fr;
  }

  .ha-link {
    flex-direction: row;
    justify-content: flex-start;
    gap: 10px;
    padding: 4px 0;
  }

  .ha-link .link-track {
    width: 120px;
  }

  .ha-bottom {
    grid-template-columns: 1fr;
  }
}

@media (max-width: 760px) {
  .ha-hero {
    flex-direction: column;
    align-items: stretch;
    padding: 18px;
  }

  .hero-actions {
    flex-direction: row;
  }

  .hero-copy h1 {
    font-size: 22px;
  }

  .terminal-foot {
    flex-direction: column;
    gap: 4px;
  }
}
</style>

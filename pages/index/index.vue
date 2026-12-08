<template>
  <scroll-view class="page" scroll-y :show-scrollbar="false" :scroll-into-view="resultScrollTarget" scroll-with-animation>
    <view class="content">
      <view class="identity">
        <view class="identity-field">
          <text class="label">FaceID</text>
          <input class="input" v-model="faceID" :disabled="busy" maxlength="64" placeholder="录入与验证使用同一标识" />
        </view>
        <button class="website-button" :disabled="busy" aria-label="打开 HelloFace 官网" @click="openWebsite">🌍</button>
      </view>
      <button class="action" :disabled="busy" @click="enroll">相机录入人脸</button>
      <view class="verification-card">
        <text class="section-title">1:1 人脸验证</text>
        <label class="liveness-row">
          <view class="liveness-copy">
            <text class="liveness-title">静默活体</text>
            <text class="liveness-detail">无需指定动作，检测是否为真人</text>
          </view>
          <switch class="liveness-switch" :checked="silentLiveness" :disabled="busy" color="#6865C6" @change="changeSilent" />
        </label>
        <label class="liveness-row">
          <view class="liveness-copy">
            <text class="liveness-title">动作活体</text>
            <text class="liveness-detail">勾选需要完成的动作</text>
          </view>
          <switch class="liveness-switch" :checked="actionLiveness" :disabled="busy" color="#6865C6" @change="changeActionMode($event, false)" />
        </label>
        <view v-if="actionLiveness" class="action-selection">
          <text class="liveness-detail">至少选择一个动作，按下方顺序执行</text>
          <checkbox-group class="action-options" @change="changeSelectedActions($event, false)">
            <label v-for="item in actionOptions" :key="item.value" class="action-option">
              <checkbox class="action-checkbox" :value="item.value" :checked="verifyActions.includes(item.value)"
                :disabled="busy || (verifyActions.length == 1 && verifyActions.includes(item.value))" color="#6865C6" />
              <text class="action-name">{{ item.label }}</text>
            </label>
          </checkbox-group>
        </view>
        <view class="mode-summary">
          <text class="mode-title">{{ verificationMode }}</text>
          <text class="mode-detail">{{ verificationHint }}</text>
        </view>
        <button class="action verify-action" :disabled="busy" @click="verify">开始 1:1 验证</button>
      </view>
      <view class="verification-card">
        <text class="section-title">独立活体检测</text>
        <text class="feature-note">不比对身份，无需 FaceID 或基准。静默活体始终开启，可叠加动作。</text>
        <label class="liveness-row">
          <view class="liveness-copy">
            <text class="liveness-title">动作活体</text>
            <text class="liveness-detail">勾选需要完成的动作</text>
          </view>
          <switch class="liveness-switch" :checked="livenessActions" :disabled="busy" color="#6865C6" @change="changeActionMode($event, true)" />
        </label>
        <view v-if="livenessActions" class="action-selection">
          <text class="liveness-detail">至少选择一个动作，按下方顺序执行</text>
          <checkbox-group class="action-options" @change="changeSelectedActions($event, true)">
            <label v-for="item in actionOptions" :key="item.value" class="action-option">
              <checkbox class="action-checkbox" :value="item.value" :checked="detectActions.includes(item.value)"
                :disabled="busy || (detectActions.length == 1 && detectActions.includes(item.value))" color="#6865C6" />
              <text class="action-name">{{ item.label }}</text>
            </label>
          </checkbox-group>
        </view>
        <button class="action verify-action" :disabled="busy" @click="detect">开始活体检测</button>
      </view>
      <button class="action" :disabled="busy" @click="syncDemo('图片')">同步演示人脸图片</button>
      <button class="action" :disabled="busy" @click="syncDemo('特征')">同步演示人脸特征</button>
      <button class="action" :disabled="busy" @click="remove">删除人脸信息</button>
      <view v-if="resultStatus.length > 0 || resultText.length > 0 || resultFrames.length > 0" id="demo-result" class="result-card">
        <view id="demo-result-body" class="result-body">
          <view class="result-copy">
            <text v-if="resultStatus.length > 0" class="result-field">code: {{ resultCode }}</text>
            <text v-if="resultStatus.length > 0" class="result-status" :class="resultStatusTone">msg: {{ resultStatus }}</text>
            <text v-if="resultText.length > 0" class="result-field">{{ resultText }}</text>
            <!-- #ifdef APP -->
            <button v-if="resultCode == 102" class="result-settings" :disabled="busy" @click="openCameraSettings">去设置</button>
            <!-- #endif -->
          </view>
          <image v-for="frame in resultFrames" :key="frame.generation" class="result-frame" :src="frame.src" mode="aspectFit"
            :style="{ width: frame.width + 'px', height: frame.height + 'px' }" aria-label="检测结束时的相机画面"
            @error="onResultFrameError(frame.generation)" />
        </view>
      </view>
      <text class="contact-email">邮箱：FaceAISDK.Service@gmail.com</text>
    </view>
  </scroll-view>
</template>
<script>
// #ifdef APP
import { enrollFace, verifyFace, detectLiveness, syncFaceImage, syncFaceFeature, deleteFace, cancel } from '@/uni_modules/HelloFace-Verify'
import { demoImageBase64, demoFeature, demoFeatureSpaceID } from '@/demo/face-reference.js'
// #endif
export default {
  data() {
    return { faceID: 'demo-user', silentLiveness: true, actionLiveness: true, livenessActions: true, busy: false,
      actionOptions: [{ value: 'blink', label: '眨眼' }, { value: 'openMouth', label: '张嘴' },
        { value: 'shakeHead', label: '摇头' }, { value: 'nodHead', label: '点头' }],
      verifyActions: ['blink', 'nodHead'], detectActions: ['blink', 'nodHead'],
      resultStatus: '', resultCode: -1, resultScrollTarget: '', resultGeneration: 0,
      resultFrames: [], resultText: '' }
  },
  computed: {
    resultStatusTone() {
      if (this.resultCode == 0) return 'result-passed'
      return this.resultCode == 103 ? 'result-cancelled' : 'result-rejected'
    },
    verificationMode() {
      if (this.silentLiveness) return this.actionLiveness ? '静默 + 动作活体' : '仅静默活体'
      return this.actionLiveness ? '仅动作活体' : '仅人脸比对'
    },
    verificationHint() {
      if (!this.actionLiveness) {
        return this.silentLiveness ? '正对镜头即可，无需做指定动作。' : '两个活体均已关闭，本次只做 1:1 人脸比对。'
      }
      const names = this.actionOptions.filter(item => this.verifyActions.includes(item.value)).map(item => item.label)
      return '正对镜头，按提示完成' + names.join('、') + '。'
    }
  },
  onShow() {
    // #ifdef APP
    if (this.resultCode == 102 && uni.getAppAuthorizeSetting().cameraAuthorized == 'authorized') {
      this.resultCode = 0
      this.resultStatus = '相机权限已开启，请重试'
      this.resultText = ''
    }
    // #endif
  },
  // #ifdef APP
  onResize() {
    this.measureResultFrame(this.resultGeneration)
  },
  // #endif
  onUnload() {
    this.resultGeneration++
    this.resultFrames = []
    // #ifdef APP
    // 先停止结果展示，再取消相机，避免迟到回调在离页后弹出 Toast。
    if (!this.busy) return
    uni.hideLoading()
    this.busy = false
    cancel()
    // #endif
  },
  methods: {
    // 将这三个调用绑定到相应按钮。插件负责相机、权限申请和 SDK 初始化。
    enroll() {
      if (!this.begin('正在录入人脸…')) return
      // #ifdef APP
      enrollFace({
        faceID: this.faceID,
        overwrite: true, // 方便重复体验；仍需在原生页面确认保存。
        success: this.showResult,
        fail: this.showError,
        complete: this.finish
      })
      // #endif
    },
    verify() {
      const actions = this.actionLiveness ? this.verifyActions.slice() : []
      if (this.busy || (this.actionLiveness && !this.requireAction(actions))) return
      if (!this.begin('正在验证身份…')) return
      // #ifdef APP
      verifyFace({
        faceID: this.faceID,
        // 两项独立传入；同时开启时，两种活体都参与本次验证。
        silentLiveness: this.silentLiveness,
        actions: actions,
        success: this.showResult,
        fail: this.showError,
        complete: this.finish
      })
      // #endif
    },
    detect() {
      const actions = this.livenessActions ? this.detectActions.slice() : []
      if (this.busy || (this.livenessActions && !this.requireAction(actions))) return
      if (!this.begin('正在检测活体…')) return
      // #ifdef APP
      // SDK 的独立活体始终静默；只传可选动作，不传 faceID 或身份基准。
      detectLiveness({
        actions: actions,
        success: this.showResult,
        fail: this.showError,
        complete: this.finish
      })
      // #endif
    },
    syncDemo(kind) {
      if (!this.begin('正在同步' + kind + '…')) return
      // #ifdef APP
      this.submitDemoSync(kind, this.faceID.trim(), false)
      // #endif
    },
    // #ifdef APP
    submitDemoSync(kind, faceID, overwrite) {
      const generation = this.resultGeneration
      const loading = '正在同步' + kind
      this.resultText = loading + '…'
      uni.showLoading({ title: loading, mask: true })
      let needsConfirmation = false
      const fail = (error) => {
        if (!this.isCurrentOperation(generation)) return
        needsConfirmation = !overwrite && error.code == 106
        if (!needsConfirmation) this.showError(error)
      }
      // 等插件完成本次调用后再提示覆盖。
      const complete = () => {
        if (!this.isCurrentOperation(generation)) return
        if (needsConfirmation) {
          uni.hideLoading()
          this.resultText = '等待确认覆盖…'
          this.confirmReferenceChange('替换人脸基准？',
            '「' + faceID + '」已有本机人脸基准。继续将用演示数据替换。', '确认替换',
            () => this.submitDemoSync(kind, faceID, true))
        } else {
          this.busy = false
        }
      }
      if (kind == '图片') {
        syncFaceImage({ faceID: faceID, imageBase64: demoImageBase64, overwrite: overwrite,
          success: this.showResult, fail: fail, complete: complete })
      } else {
        syncFaceFeature({ faceID: faceID, feature: demoFeature, featureSpaceID: demoFeatureSpaceID, overwrite: overwrite,
          success: this.showResult, fail: fail, complete: complete })
      }
    },
    // #endif
    remove() {
      if (!this.begin('等待删除确认…')) return
      // #ifdef APP
      const faceID = this.faceID.trim()
      this.confirmReferenceChange('删除人脸信息', '确认删除「' + faceID + '」的本机人脸基准？', '确定', () => {
        deleteFace({ faceID: faceID, success: this.showResult, fail: this.showError, complete: this.finish })
      })
      // #endif
    },

    // #ifdef APP
    isCurrentOperation(generation) {
      return this.busy && generation == this.resultGeneration
    },
    confirmReferenceChange(title, content, confirmText, onConfirm) {
      const generation = this.resultGeneration
      uni.showModal({
        title: title, content: content, confirmText: confirmText,
        success: (modal) => {
          if (!this.isCurrentOperation(generation)) return
          if (modal.confirm) onConfirm()
          else this.endPrompt(103, '已取消')
        },
        fail: () => {
          if (this.isCurrentOperation(generation)) this.endPrompt(-1, '操作未完成')
        }
      })
    },
    endPrompt(code, message) {
      this.busy = false
      this.presentResult(code, message, '', false)
    },
    // #endif
    // complete 用于恢复按钮，结果已在 success 或 fail 中展示。
    finish() { this.busy = false },
    begin(message) {
      if (this.busy) return false
      // #ifndef APP
      this.resultText = '请在 App 真机体验：Android、iOS 或鸿蒙。'
      uni.showToast({ title: '请在 App 真机体验', icon: 'none' })
      return false
      // #endif
      // #ifdef APP
      uni.hideKeyboard()
      this.busy = true
      this.resultStatus = ''
      this.resultCode = -1
      this.resultScrollTarget = ''
      this.resultGeneration++
      this.resultFrames = []
      this.resultText = message
      return true
      // #endif
    },
    openWebsite() {
      uni.navigateTo({ url: '/pages/website/index' })
    },
    // #ifdef APP
    openCameraSettings() {
      if (this.busy || this.resultCode != 102) return
      uni.openAppAuthorizeSetting({
        fail: () => { uni.showToast({ title: '请在系统设置中开启相机权限', icon: 'none' }) }
      })
    },
    // #endif
    changeSilent(event) {
      if (!this.busy) this.silentLiveness = event.detail.value
    },
    changeActionMode(event, standalone) {
      if (this.busy) return
      const enabled = event.detail.value
      if (standalone) {
        if (enabled && this.detectActions.length == 0) this.detectActions = ['blink']
        this.livenessActions = enabled
      } else {
        if (enabled && this.verifyActions.length == 0) this.verifyActions = ['blink']
        this.actionLiveness = enabled
      }
    },
    changeSelectedActions(event, standalone) {
      if (this.busy) return
      // 固定执行顺序，不依赖不同平台 checkbox-group 返回值的排列。
      const actions = this.actionOptions.filter(item => event.detail.value.includes(item.value)).map(item => item.value)
      if (!this.requireAction(actions)) return
      if (standalone) this.detectActions = actions
      else this.verifyActions = actions
    },
    requireAction(actions) {
      if (actions.length > 0) return true
      uni.showToast({ title: '请至少选择一个动作', icon: 'none' })
      return false
    },

    onResultFrameError(generation) {
      if (generation == this.resultGeneration) this.resultFrames = []
    },
    // #ifdef APP
    measureResultFrame(generation) {
      if (this.resultFrames.length == 0) return
      uni.createSelectorQuery().in(this).select('#demo-result-body').boundingClientRect(rect => {
        if (rect != null) this.applyResultFrameWidth(generation, rect.width)
      }).exec()
    },
    applyResultFrameWidth(generation, contentWidth) {
      if (generation != this.resultGeneration || this.resultFrames.length == 0 || contentWidth <= 0) return
      this.fitResultFrame(this.resultFrames[0], Math.max(1, Math.min(160, Math.floor(contentWidth * 0.42))))
    },
    fitResultFrame(frame, maxWidth) {
      const scale = Math.min(maxWidth / frame.pixelWidth, 120 / frame.pixelHeight)
      frame.width = Math.max(1, Math.round(frame.pixelWidth * scale))
      frame.height = Math.max(1, Math.round(frame.pixelHeight * scale))
    },
    // success 也包含正常完成但未通过的识别。业务是否放行应判断 passed === true。
    showResult(result) {
      if (!this.busy) return
      const details = []
      const faceID = result.faceID ?? ''
      if (faceID.length > 0) details.push('faceID: ' + faceID)
      if (result.passed != null) details.push('passed: ' + result.passed)
      if (result.outcome != null) details.push('outcome: ' + result.outcome)
      if (result.similarity != null) details.push('similarity: ' + result.similarity.toFixed(4))
      if (result.livenessScore != null) details.push('livenessScore: ' + result.livenessScore.toFixed(4))
      const jpeg = result.frameJpegBase64
      const width = result.frameWidth ?? 0
      const height = result.frameHeight ?? 0
      if (typeof jpeg == 'string' && jpeg.length > 0 && width > 0 && height > 0) {
        const frame = { generation: this.resultGeneration, src: 'data:image/jpeg;base64,' + jpeg,
          pixelWidth: width, pixelHeight: height, width: 0, height: 0 }
        this.fitResultFrame(frame, 96)
        this.resultFrames = [frame]
      }
      this.presentResult(result.code, result.msg, details.join('\n'), true)
    },
    showError(error) {
      if (!this.busy) return
      const details = []
      const faceID = error.faceID ?? ''
      if (faceID.length > 0) details.push('faceID: ' + faceID)
      if (error.errCode != null) details.push('errCode: ' + error.errCode)
      if (error.sdkCode != null) details.push('sdkCode: ' + error.sdkCode)
      this.presentResult(error.code, error.msg, details.join('\n'), true)
    },
    presentResult(code, message, details, toast) {
      this.resultCode = code
      this.resultStatus = message
      this.resultText = details
      const generation = this.resultGeneration
      this.$nextTick(() => {
        if (generation != this.resultGeneration) return
        this.measureResultFrame(generation)
        this.resultScrollTarget = 'demo-result'
      })
      if (toast) {
        // 先关闭加载提示，再显示结果提示。
        uni.hideLoading()
        uni.showToast({ title: message, icon: 'none', duration: 2000 })
      }
    }
    // #endif
  }
}
</script>
<style>
@import "../../demo/index.css";
</style>

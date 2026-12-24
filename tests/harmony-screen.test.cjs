const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const { test } = require('node:test')
const ts = require('./helpers/typescript.cjs')
const flush = () => new Promise(resolve => setImmediate(resolve))

// Run the actual flow/window cleanup with controllable native boundaries.
function loadFlow(brightness = -1, keepScreenOn = false, method = 'enrollFace', params = {}, saveReference = async () => {}) {
  const filename = path.resolve(__dirname, '../uni_modules/HelloFace-Verify/utssdk/app-harmony/HelloFaceVerifyCamera.ets')
  const source = fs.readFileSync(filename, 'utf8')
  const compiled = ts.transpileModule(source.slice(source.indexOf('export class CameraFlow')), {
    compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS }
  }).outputText
  const changes = [], results = [], speech = [], exports = {}
  const image = { PixelMapFormat: { RGBA_8888: 'rgba' } }
  const prompt = { openCustomDialog: async () => {}, closeCustomDialog: async () => {} }
  const mainWindow = {
    on() {}, off() {},
    isWindowShowing: () => true,
    getUIContext: () => ({ px2vp: n => n, getPromptAction: () => prompt }),
    getWindowProperties: () => ({ brightness, isKeepScreenOn: keepScreenOn, windowRect: { width: 360, height: 640 } }),
    getWindowAvoidArea: () => Object.fromEntries(['topRect', 'bottomRect', 'leftRect', 'rightRect'].map(k => [k, { width: 0, height: 0 }])),
    async setWindowKeepScreenOn(value) { changes.push(['keep', value]) },
    async setWindowBrightness(value) { changes.push(['brightness', value]) }
  }
  const sdk = { close() {} }
  vm.runInNewContext(compiled, { exports, image,
    unwrap: value => value,
    FaceAction: { BLINK: 1 },
    FaceCaptureConfig: { enrollment: () => 'enrollment' },
    FaceLivenessConfig: class { constructor(...args) { this.args = args } },
    FaceVerificationConfig: class { constructor(...args) { this.args = args } },
    i18n: { System: { getSystemLanguage: () => 'zh-Hans' } },
    HelloFaceVerifyStrings: class { voiceLocale = 'zh-CN' },
    HelloFaceVerifySpeech: class {
      static stopFinishingPrompt() {}
      finishCurrentPrompt() { speech.push('finish') }
      close() { speech.push('close') }
    },
    FaceFlowOutcome: { 0: 'PASSED', 1: 'NOT_MATCHED' },
    ReferenceStore: class { save(id, feature) { return saveReference(id, feature) } },
    util: { Base64Helper: class { encodeToStringSync(bytes) { return Buffer.from(bytes).toString('base64') } } },
    window: { WindowEventType: { WINDOW_HIDDEN: 0 }, AvoidAreaType: { TYPE_SYSTEM: 0, TYPE_NAVIGATION_INDICATOR: 1 } },
    ComponentContent: class { dispose() {} }, wrapBuilder: fn => fn, cameraDialog() {},
    Color: { Transparent: 0 }, DialogAlignment: { Center: 0 }, ImmersiveMode: { EXTEND: 0 },
    envelope: (...args) => JSON.stringify(args), errorEnvelope: error => error.message,
    BridgeError: class extends Error {}
  }, { filename })
  const flow = new exports.CameraFlow({}, mainWindow, sdk, method, params, undefined, () => {}, result => results.push(result))
  return { flow, mainWindow, changes, results, speech, image, sdk }
}

test('Harmony SDK: enrollment config and threshold positions keep recording and multi-face disabled', async () => {
  for (const [method, params, expected] of [
    ['enrollFace', {}, 'enrollment'],
    ['detectLiveness', {}, [[], 3000, 15000, false, false, 0.88]],
    ['detectLiveness', { actions: ['blink'], rgbLivenessThreshold: 0.99 }, [[1], 3000, 15000, false, false, 0.99]],
    ['verifyFace', {}, ['ref', 0.80, true, [], 3000, 15000, false, false, 0.88]],
    ['verifyFace', { threshold: 0, silentLiveness: false, rgbLivenessThreshold: 0.80 },
      ['ref', 0, false, [], 3000, 15000, false, false, 0.80]]
  ]) {
    const { flow, sdk } = loadFlow(-1, false, method, params)
    flow.reference = 'ref'
    sdk.whenReady = async () => true
    const stop = new Error('stop before opening camera')
    const start = config => {
      assert.deepEqual(structuredClone(config.args ?? config), expected)
      throw stop
    }
    sdk.capture = () => ({ startCameraCapture: start })
    sdk.liveness = () => ({ startCameraLiveness: start })
    sdk.verification = () => ({ startCameraVerification: start })
    await assert.rejects(flow.setup('surface'), error => error === stop)
  }
})

test('Harmony screen: capture and restore original window brightness, including system-following mode', async () => {
  for (const previous of [-1, 0.35, 1]) {
    const { flow, changes } = loadFlow(previous)
    flow.open()
    await flow.screenTask
    assert.deepEqual(changes, [['keep', true], ['brightness', 1]])
    await flow.shutdown()
    assert.deepEqual(changes, [['keep', true], ['brightness', 1], ['brightness', previous], ['keep', false]])
    await flow.restoreScreen()
    assert.equal(changes.length, 4)
  }
})

test('Harmony screen: cancel waits for a pending maximum-brightness update before restoring', async () => {
  const { flow, mainWindow, changes, results } = loadFlow(0.42)
  let release
  mainWindow.setWindowBrightness = value => {
    changes.push(['brightness', value])
    return value === 1 ? new Promise(resolve => { release = resolve }) : Promise.resolve()
  }
  flow.open()
  await flush()
  flow.cancel()
  await flush()
  assert.deepEqual(changes, [['keep', true], ['brightness', 1]])
  assert.equal(results.length, 0)
  release()
  await flush()
  assert.deepEqual(changes, [['keep', true], ['brightness', 1], ['brightness', 0.42], ['keep', false]])
  assert.equal(results.length, 1)
})

test('Harmony screen: going to background restores brightness even while enrollment is committing', async () => {
  const { flow, changes, results } = loadFlow(-1, true)
  flow.open()
  await flow.screenTask
  flow.committing = true
  flow.visibility(0)
  await flow.screenTask
  assert.deepEqual(changes, [['keep', true], ['brightness', 1], ['brightness', -1], ['keep', true]])
  assert.equal(results.length, 0)
  flow.committing = false
  flow.cancel()
  await flush()
  assert.equal(changes.length, 4)
  assert.equal(results.length, 1)
})

test('Harmony screen: cancelling before screen setup finishes never applies late maximum brightness', async () => {
  const { flow, mainWindow, changes, results } = loadFlow()
  let release
  mainWindow.setWindowKeepScreenOn = value => {
    changes.push(['keep', value])
    return value ? new Promise(resolve => { release = resolve }) : Promise.resolve()
  }
  flow.open()
  flow.cancel()
  release()
  await flush()
  assert.deepEqual(changes, [['keep', true], ['keep', false]])
  assert.equal(results.length, 1)
})

test('Harmony enrollment preview passes the SDK pixels to ImageKit as RGBA', async () => {
  const { flow, image } = loadFlow()
  const pixels = new Uint8Array([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255])
  const photo = { release: async () => {} }
  let shown
  image.createPixelMap = async (buffer, options) => {
    assert.equal(buffer, pixels.buffer)
    assert.equal(options.srcPixelFormat, image.PixelMapFormat.RGBA_8888)
    assert.equal(options.pixelFormat, image.PixelMapFormat.RGBA_8888)
    assert.deepEqual([options.size.width, options.size.height], [2, 2])
    return photo
  }
  flow.onCapture = (preview, ready) => { if (ready) shown = preview }
  flow.result({ isPassed: () => true, feature: 'sample', alignedRgba: pixels.buffer, alignedSide: 2 })
  await flush()
  assert.equal(shown, photo)
})

test('Harmony releases a late enrollment preview once after retake or cancellation', async () => {
  for (const action of ['retake', 'cancel']) {
    const { flow, image } = loadFlow()
    const shown = []
    let finishPreview, releases = 0
    const sample = { isPassed: () => true, feature: 'sample', alignedRgba: new ArrayBuffer(4), alignedSide: 1 }
    image.createPixelMap = () => new Promise(resolve => { finishPreview = resolve })
    flow.onCapture = (preview, ready) => { if (ready) shown.push(preview) }
    flow.result(sample)
    await flush()
    if (action === 'retake') {
      flow.restart = async () => {}
      flow.retake()
      flow.result({ ...sample, feature: 'next', alignedRgba: undefined })
    } else {
      flow.cancel()
    }
    await flush()
    finishPreview({ release: async () => { releases++ } })
    await flush()
    flow.cancel()
    await flush()
    assert.deepEqual(shown, action === 'retake' ? [undefined] : [])
    assert.equal(releases, 1)
  }
})

test('Harmony enrollment returns only the confirmed attempt and its optional SDK frame', async () => {
  const jpeg = new Uint8Array([255, 216, 255, 217]).buffer
  for (const withFrame of [true, false]) {
    let finishSave
    const { flow, results } = loadFlow(-1, false, 'enrollFace', { faceID: 'u' }, (id, feature) => {
      assert.deepEqual([id, feature], ['u', 'confirmed'])
      return new Promise(resolve => { finishSave = resolve })
    })
    const passed = { isPassed: () => true, outcome: 0 }
    flow.captured = { ...passed, feature: 'discarded', frameJpeg: jpeg, frameWidth: 720, frameHeight: 540 }
    flow.restart = async () => {}
    flow.retake()
    assert.equal(flow.captured, undefined)
    flow.captured = { ...passed, feature: 'confirmed', alignedSide: 333,
      ...(withFrame ? { frameJpeg: jpeg, frameWidth: 540, frameHeight: 720 } : {}) }
    flow.confirm()
    flow.cancel()
    await flush()
    assert.equal(results.length, 0)
    finishSave()
    await flush()
    assert.equal(results.length, 1)
    const [event, code, , data] = JSON.parse(results[0])
    assert.deepEqual([event, code, data.feature], ['result', 'OK', 'confirmed'])
    assert.deepEqual([data.frameJpegBase64, data.frameWidth, data.frameHeight], withFrame
      ? ['/9j/2Q==', 540, 720] : [undefined, undefined, undefined])
  }
})

test('Harmony verification and liveness return their result while speech is finishing', async () => {
  for (const [method, params, passed] of [
    ['verifyFace', { silentLiveness: false, actions: [] }, true],
    ['verifyFace', { silentLiveness: true, actions: [] }, false],
    ['verifyFace', { silentLiveness: false, actions: ['blink'] }, true],
    ['detectLiveness', {}, true]
  ]) {
    const { flow, results, speech } = loadFlow(-1, false, method, params)
    flow.open()
    flow.result({ isPassed: () => passed, outcome: passed ? 0 : 1 })
    await flush()
    assert.deepEqual(speech, ['finish'])
    assert.equal(JSON.parse(results[0])[3].passed, passed)
  }
})

test('Harmony closes speech immediately on cancellation, backgrounding or a flow error', async () => {
  for (const endFlow of [flow => flow.cancel(), flow => flow.visibility(0), flow => flow.fail(new Error('Failed'))]) {
    const { flow, results, speech } = loadFlow(-1, false, 'verifyFace')
    flow.open()
    endFlow(flow)
    assert.deepEqual(speech, ['close'])
    await flush()
    assert.equal(results.length, 1)
  }
})

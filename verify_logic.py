# 用 Python 复刻两端关键逻辑，验证行为是否与预期一致（不依赖设备）
import re

def patch_brightness_allowed(state):
    """JBBrightnessAllowedUncached 的等价实现"""
    if not state['isSB'] or state['isPrefs']: return False
    if state['muted'] or not state['enableThermal'] or not state['lockBrightness']: return False
    if state['safetyValve'] and state['thermal'] >= 2: return False
    if state['skipLowPower'] and state['lowPower']: return False
    if state['skipScreenOff'] and state['locked']: return False
    if state['onlyCharging'] and not state['charging']: return False
    return True

def target120(state):
    if state['muted'] or not state['enable120'] or state['isPrefs']: return 0
    fps = state['appFPS'].get(state['bid'], None)
    if fps is None:
        fps = state['targetFPS'] if state['lock120Global'] else 0
    if fps <= 0: return 0
    if state['foregroundOnly'] and not state['fg']: return 0
    if state['lowPower60'] and state['lowPower']: return min(fps, 60)
    if state['thermalDropFPS']:
        if state['thermal'] >= 2: return min(fps, 60)
        if state['thermal'] == 1: return min(fps, 90)
    return fps

base = dict(isSB=True, isPrefs=False, muted=False, enableThermal=True, lockBrightness=True,
            safetyValve=True, skipLowPower=True, skipScreenOff=True, onlyCharging=False,
            thermal=0, lowPower=False, locked=False, charging=False,
            enable120=True, appFPS={}, targetFPS=120, lock120Global=True,
            foregroundOnly=False, lowPower60=True, thermalDropFPS=False, bid='com.tencent.xin', fg=True)

cases = [
    ("默认状态应锁亮度", patch_brightness_allowed(base) is True),
    ("过热 Serious 应放开", patch_brightness_allowed({**base,'thermal':2}) is False),
    ("低电量应放开", patch_brightness_allowed({**base,'lowPower':True}) is False),
    ("息屏应放开", patch_brightness_allowed({**base,'locked':True}) is False),
    ("仅插电但没插应放开", patch_brightness_allowed({**base,'onlyCharging':True}) is False),
    ("仅插电且插着应锁", patch_brightness_allowed({**base,'onlyCharging':True,'charging':True}) is True),
    ("设置App绝不锁", patch_brightness_allowed({**base,'isPrefs':True}) is False),
    ("非SB绝不锁", patch_brightness_allowed({**base,'isSB':False}) is False),
    ("关温控不锁", patch_brightness_allowed({**base,'enableThermal':False}) is False),
    ("默认应 120", target120(base) == 120),
    ("低电量回 60", target120({**base,'lowPower':True}) == 60),
    ("发热降 90", target120({**base,'thermalDropFPS':True,'thermal':1}) == 90),
    ("严重降 60", target120({**base,'thermalDropFPS':True,'thermal':2}) == 60),
    ("单应用 60 覆盖全局", target120({**base,'appFPS':{'com.tencent.xin':60}}) == 60),
    ("非全局无单应用=不干预", target120({**base,'lock120Global':False}) == 0),
    ("非全局但配过=生效", target120({**base,'lock120Global':False,'appFPS':{'com.tencent.xin':90}}) == 90),
    ("只前台+在后台=0", target120({**base,'foregroundOnly':True,'fg':False}) == 0),
    ("设置App不干预帧率", target120({**base,'isPrefs':True}) == 0),
    ("关120开关=0", target120({**base,'enable120':False}) == 0),
]
fail=0
for name, ok in cases:
    print(('  ✅ ' if ok else '  ❌ ')+name)
    if not ok: fail+=1
print(('全部通过 %d 项' % len(cases)) if fail==0 else ('失败 %d 项' % fail))

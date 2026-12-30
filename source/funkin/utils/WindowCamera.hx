package funkin.utils;

import funkin.backend.FunkinCamera;

/**
 * 一台能被「假窗口」直接接管的相机。
 *
 * 为什么需要它：假窗口要缩小内容并把它挪到屏幕中央，这件事有两套做法——
 *
 * 1. 在 `FlxG.signals.postUpdate` 里抢写 `cam.scroll` / `cam.zoom`（我们原来的做法）。
 *    但 `FlxCamera.update()` 每帧都会跑 `updateScroll()` → `bindScrollPos(scroll)`，
 *    而 `PlayState` 的 `camZooming` 每帧还会把 `camGame.zoom` 往 `defaultCamZoom` 拉，
 *    于是「它写一次、我们写回一次」反复发生。每写一次 `zoom` 就会走
 *    `set_zoom` → `setScale` → `calcMarginX/Y` → `updateScrollRect` → `cameraResized` 事件，
 *    画面就抖。
 *
 * 2. 直接在相机的 `update()` 里接管（本类做法，和 Shadow Engine 的 PsychCamera 同思路）。
 *    假窗口期间跳过父类那套 follow/bindScrollPos，取景值由我们自己写死，
 *    渲染阶段读到的就是最终值，不存在「两套值交替生效」。
 *
 * 只在 `fwActive` 为真时接管；平时完全走父类行为。
 */
@:access(flixel.FlxCamera)
class WindowCamera extends FunkinCamera
{
	/** 是否由假窗口接管取景。 */
	public var fwActive:Bool = false;
	/** 接管期间要用的缩放，<=0 表示不改。 */
	public var fwZoom:Float = 0;
	/** 接管期间要用的 scroll（世界坐标，等于 -窗口左上角/fwZoom）。 */
	public var fwScrollX:Float = 0;
	public var fwScrollY:Float = 0;

	override public function update(elapsed:Float):Void
	{
		if (!fwActive)
		{
			super.update(elapsed);
			return;
		}

		// 接管：先定缩放（只在真的变了才写，避免每帧触发 setScale），再定取景。
		if (fwZoom > 0 && Math.abs(zoom - fwZoom) > 0.0001) zoom = fwZoom;
		scroll.set(fwScrollX, fwScrollY);

		// 特效照旧更新，但不再走父类的 follow / updateScroll，
		// 否则 bindScrollPos 会把我们刚写的 scroll 按 bounds 夹回去。
		// （updateFlash/updateFade/updateShake 是父类 private，类上已声明 @:access(flixel.FlxCamera)）
		updateFlash(elapsed);
		updateFade(elapsed);
		updateShake(elapsed);
		updateFlashSpritePosition();
	}
}

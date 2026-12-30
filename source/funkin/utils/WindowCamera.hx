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
	/**
	 * 接管期间窗口左上角在屏幕上的位置（逻辑坐标，FlxG.width/height 空间）。
	 * 只存这个、不存预算好的 scroll，是因为缩放和取景必须用「同一时刻的 zoom」：
	 * 若外部先按目标 zoom 算好 scroll 再传进来，而 zoom 因为阈值没写进去，
	 * 这一帧的 (scroll, zoom) 就不自洽，画面会顺着缩放往一边漂。
	 */
	public var fwOx:Float = 0;
	public var fwOy:Float = 0;

	/**
	 * 平移通道选择。
	 *
	 * HUD 层上的箭头/血条/分数都是 `scrollFactor = 0`（StrumNote.hx:74 `scrollFactor.set()`），
	 * 相机 scroll 对它们完全无效 —— 于是缩放后它们只会朝相机左上角收缩、不肯跟着窗口走，
	 * 看起来就是「HUD 没动」「箭头和内容分离」。对这类层必须改用相机自身坐标平移：
	 *   screen = cam.x + obj.x * zoom
	 * 所以 HUD 层设 fwUseCamXY = true，内容层（scrollFactor 多为 1）继续用 scroll。
	 */
	public var fwUseCamXY:Bool = false;

	override public function update(elapsed:Float):Void
	{
		if (!fwActive)
		{
			super.update(elapsed);
			return;
		}

		// 接管：先定缩放（只在真的变了才写，避免每帧触发 setScale），再按**当前真实 zoom** 定取景。
		// scroll.x = -窗口左上角x / zoom 保证 world=0 一像素不差地落在 (fwOx, fwOy)，
		// 与这一帧实际生效的 zoom 严格自洽，缩放过程中不会出现「内容往一侧漂」。
		if (fwZoom > 0 && Math.abs(zoom - fwZoom) > 0.002) zoom = fwZoom;

		if (fwUseCamXY)
		{
			// scrollFactor = 0 的层：靠相机自身位置把整层搬到窗口左上角
			if (Math.abs(x - fwOx) > 0.01) x = fwOx;
			if (Math.abs(y - fwOy) > 0.01) y = fwOy;
			if (scroll.x != 0 || scroll.y != 0) scroll.set(0, 0);
		}
		else
		{
			// scrollFactor = 1 的层：scroll.x = -窗口左上角x / zoom
			// 保证 world=0 一像素不差地落在 (fwOx, fwOy)，与这一帧实际生效的 zoom 严格自洽。
			scroll.set(-fwOx / zoom, -fwOy / zoom);
		}

		// 特效照旧更新，但不再走父类的 follow / updateScroll，
		// 否则 bindScrollPos 会把我们刚写的 scroll 按 bounds 夹回去。
		// （updateFlash/updateFade/updateShake 是父类 private，类上已声明 @:access(flixel.FlxCamera)）
		updateFlash(elapsed);
		updateFade(elapsed);
		updateShake(elapsed);
		updateFlashSpritePosition();
	}
}

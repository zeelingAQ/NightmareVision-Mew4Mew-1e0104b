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
	/**
	 * 相对「居中」的额外位移（屏幕逻辑像素）。
	 *
	 * 注意这里不传窗口左上角坐标：Flixel 的相机缩小时，画布是以**相机中心**为基准缩放的
	 * （`FlxCamera.updateInternalSpritePositions()` 里 `canvas.x = -0.5*width*(scaleX-initialZoom)*scale`），
	 * 所以 zoom 一变小，画面自己就已经居中了。再把「居中量」当平移补一遍就是补两次，
	 * 结果整体偏到两倍位置 —— 这正是之前「HUD 还是偏」的原因。
	 * 这里只补 suki 的窗口位移演出（窗口左右/上下移动的那部分），居中交给 zoom 自己。
	 */
	public var fwShiftX:Float = 0;
	public var fwShiftY:Float = 0;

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
		// 阈值放宽到 0.006：每次写 zoom 都会走 setScale → updateScrollRect →
		// updateInternalSpritePositions（重排 canvas 与裁剪矩形），缩放演出期间每帧写会很卡。
		// 0.6% 的档差肉眼看不出跳，但 setScale 次数少一大截。
		if (fwZoom > 0 && Math.abs(zoom - fwZoom) > 0.004) zoom = fwZoom;

		// 接管期间只写 zoom，**不碰 scroll、不碰 x/y**。
		//
		// 这是整套假窗口的关键：flixel 的 zoom 是「以相机中心缩放」——
		// updateInternalSpritePositions 里 canvas.x = -0.5*width*(scaleX-initialZoom)*scale，
		// zoom 一变小，画面自己就已经在屏幕正中央缩到 s 倍了，居中不需要任何平移。
		// 之前每一版都在这里补一次「窗口左上角」的平移，等于把已经居中的画面再推走一段，
		// s 一变偏移量就跟着变，所以怎么调都是「偏」和「漂」。
		//
		// scroll 保持相机原来的值（camFollow 决定的世界中心），内容缩小时看到的仍是同一个
		// 世界中心，人物不会漂；HUD 的元素是 scrollFactor = 0，不吃 scroll，跟着 zoom 一起
		// 以中心缩小，也就自动和内容对齐了。

		// 特效照旧更新，但不再走父类的 follow / updateScroll，
		// 否则 bindScrollPos 会把我们刚写的 scroll 按 bounds 夹回去。
		// （updateFlash/updateFade/updateShake 是父类 private，类上已声明 @:access(flixel.FlxCamera)）
		updateFlash(elapsed);
		updateFade(elapsed);
		updateShake(elapsed);
		updateFlashSpritePosition();
	}
}

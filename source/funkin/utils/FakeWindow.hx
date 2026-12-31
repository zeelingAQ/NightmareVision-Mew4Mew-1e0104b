package funkin.utils;

#if (android || ios)
import flixel.FlxCamera;
import flixel.FlxObject;
import flixel.FlxG;
import flixel.system.scaleModes.BaseScaleMode;

import funkin.backend.FunkinRatioScaleMode;
import flixel.util.FlxColor;
import openfl.Lib;
import openfl.events.Event;
import lime.ui.Window;
import mobile.backend.StorageSystem;

/**
 * 手机版「假窗口」。
 *
 * 桌面端模组（如 `songs/suki/window.hx`）会真去改操作系统窗口的位置/大小/透明度。
 * 手机上没有可移动窗口，于是这里把**游戏画面**当成一个窗口来变换。
 *
 * 三条铁律（都是踩过坑换来的）：
 *  1. 每帧把**真实窗口**强制恢复成全屏。脚本写 `FlxG.stage.window.width/height` 时
 *     安卓后端会真的去缩小画布，画布一缩小：画面被挤到左上角、四周露出系统底色（灰边）、
 *     相机再缩放一次就变成二次缩放（箭头被裁出视口）。所以真实窗口永远保持满屏。
 *  2. 只缩放**内容相机**，触控按键所在的相机（hitbox / 十字键 / 暂停键）豁免，
 *     按键保持原尺寸、按得到；缩放整块 `FlxG.game` 会把触控坐标一起改掉。
 *  3. 不想让模组把 `scaleMode` 换成 `PixelPerfectScaleMode`（画布会被切成小方块）。
 *
 * 窗口位置：脚本写的 `window.x/y` 会翻译成画面偏移（以进曲时的位置为基准，先居中，
 * 再叠加脚本给的位移），并且夹在屏幕内，不会再贴在左上角。
 */
class FakeWindow
{
	/** 假窗口透明度，由 WindowUtil.set_opacity 写入。 */
	public static var alpha:Float = 1;

	/** 有模组脚本在驱动窗口（WindowUtil 置位）。 */
	public static var externalWindowScript:Bool = false;

	/** 是否已挂上每帧刷新。 */
	public static var inited(default, null):Bool = false;

	/**
	 * 假窗口整体的额外偏移，单位是画面像素（本移植的逻辑宽高 = 屏幕宽高，1:1）。
	 * 正 x = 右移，负 x = 左移；正 y = 下移，负 y = 上移。
	 *
	 * 想整体挪假窗口的位置，只改这两个数就行，其它都不用动：
	 * 回放时脚本自己的位移演出会叠在它上面，不会被覆盖。
	 */
	public static var offsetX:Float = 0;
	public static var offsetY:Float = 0;

	/**
	 * 假窗口整体的额外缩放：1 = 完全按脚本要的尺寸，0.9 = 再缩小 10%，1.1 = 放大。
	 * 也可以写进 `window_offset.txt` 的第三行（跟上面的 x/y 同一个文件），改文本重启即可生效。
	 */
	public static var scaleBias:Float = 0.9;

	/**
	 * 可选覆盖文件：`<content 根>/window_offset.txt`，第一行 x、第二行 y。
	 * 存在就覆盖上面两个常量——改完这个文本、重启游戏即可，不用重新打包。
	 * 举例：第一行写 `120`、第二行写 `-40`，窗口就右移 120、上移 40。
	 */
	static var offsetRead:Bool = false;

	/**
	 * 只在第一次进假窗口时读一次。
	 * 不要做成周期性重读：/storage/emulated/0 走 FUSE，同步读文件会卡掉一帧，
	 * 表现就是画面每隔固定间隔抖一下。改完文件请重进歌曲或重启游戏。
	 */
	static function loadOffsetFile():Void
	{
		if (offsetRead) return;
		offsetRead = true;
		try
		{
			// 两个位置都找：Android/media/<包名>/ 是可见目录（普通文件管理器一眼能看到），
			// .NightmareVision/ 是 content 所在目录（默认隐藏，老办法用）。
			final candidates = [
				StorageSystem.getAssetsDirectory() + 'window_offset.txt',
				StorageSystem.getDirectory() + 'window_offset.txt'
			];
			var path:Null<String> = null;
			for (c in candidates)
			{
				if (sys.FileSystem.exists(c))
				{
					path = c;
					break;
				}
			}
			if (path == null) return;
			final lines = sys.io.File.getContent(path).split('\n');
			if (lines.length > 0)
			{
				final v = Std.parseFloat(StringTools.trim(lines[0]));
				if (!Math.isNaN(v)) offsetX = v;
			}
			if (lines.length > 1)
			{
				final v2 = Std.parseFloat(StringTools.trim(lines[1]));
				if (!Math.isNaN(v2)) offsetY = v2;
			}
			if (lines.length > 2)
			{
				final v3 = Std.parseFloat(StringTools.trim(lines[2]));
				if (!Math.isNaN(v3) && v3 > 0.005) scaleBias = Math.min(v3, 2.0);
			}
		}
		catch (e:Dynamic) {}
	}

	/** 不参与缩放的相机（触控按键所在的相机）。 */
	static var exempt:Array<FlxCamera> = [];

	/** 每个内容相机被我们改之前的原始参数。 */
	static var state:Map<FlxCamera, CamState> = new Map();

	/** 全屏黑底，避免缩小后四周露出上一帧/系统底色。 */
	static var backdrop:FlxCamera = null;

	/** 上一帧生效的缩放。 */
	static var currentScale:Float = 1;

	/** 被接管相机原本跟随的对象，退出假窗口时还原。 */
	static var savedFollow:Map<FlxCamera, Dynamic> = new Map();

	/** 进假窗口前的 camZooming 开关，退出时还原。 */
	static var savedCamZooming:Dynamic = null;

	/** 待写入的相机 scroll / zoom（postUpdate 里才落实，避开 follow 与 camZooming 覆盖）。 */
	static var pendingScrollX:Float = 0;
	static var pendingScrollY:Float = 0;
	static var pendingZoom:Map<FlxCamera, Float> = new Map();

	/** 把待写入的 scroll 落到所有被接管的相机上。 */
	static function applyPendingScroll():Void
	{
		if (state == null || currentScale >= 1) return;
		for (cam in state.keys())
		{
			if (cam == null) continue;
			// WindowCamera 在它自己的 update() 里接管取景，这里再写一遍就是两套值打架
			if (Std.isOfType(cam, WindowCamera)) continue;
			final z = pendingZoom.get(cam);
			if (z != null && z > 0 && Math.abs(cam.zoom - z) > 0.002) cam.zoom = z;
			// 不再动 scroll：zoom 是以相机中心缩放的，居中不需要平移，
			// 写 scroll 只会把这个相机原本的取景世界中心挪走，画面反而偏。
		}
	}

	/** 引擎启动时用的比例模式，模组改掉 scaleMode 后用它还原。 */
	static var savedScaleMode:BaseScaleMode = null;

	/** 脚本想要的窗口几何（脚本每帧写，我们读到后立刻把真实窗口压回全屏）。 */
	static var wantW:Float = 0;
	static var wantH:Float = 0;
	static var wantX:Float = 0;
	static var wantY:Float = 0;

	/** 进曲时的窗口位置，作为「居中」的基准，之后的位移都相对它算。 */
	static var baseX:Float = 0;
	static var baseY:Float = 0;
	static var hasBase:Bool = false;

	/** 已经给 lime 的 Window 装过尺寸/位置钩子。 */
	static var hookInstalled:Bool = false;

	/**
	 * 模组脚本（suki/window.hx 的安卓线）通过 WindowUtil 把「想让窗口多大」交过来。
	 * 只记录，原生窗口一次都不动。
	 */
	public static function noteWindowSize(w:Int, h:Int):Void
	{
		if (w > 0) wantW = w;
		if (h > 0) wantH = h;
	}

	/** 同上，位置只记录（手机上窗口一律居中）。 */
	public static function noteWindowMove(x:Int, y:Int):Void
	{
		wantX = x;
		wantY = y;
	}

	/**
	 * 把模组对原生窗口的写入变成「只记录给假窗口用」。
	 * 脚本每帧写 window.width/height/x/y，安卓后端原本会真的缩 surface 并挪位，
	 * 屏幕边沿露出窗口外面 —— 那条灰边就是这么来的。
	 */
	public static function installGeometryHook():Void
	{
		#if (android || ios)
		if (hookInstalled || FlxG.stage == null || FlxG.stage.window == null) return;
		@:privateAccess
		{
			Window.geometryHook = {
				resize: function(w:Int, h:Int, byWidth:Bool, byHeight:Bool)
				{
					// 只认真正被改的那一边：set_width 内部也会走 resize(value, __height)
					if (byWidth && w > 0) wantW = w;
					if (byHeight && h > 0) wantH = h;
				},
				move: function(x:Int, y:Int)
				{
					wantX = x;
					wantY = y;
				}
			};
		}
		hookInstalled = true;
		#end
	}

	public static function init():Void
	{
		if (inited) return;
		inited = true;
		if (Lib.current == null || Lib.current.stage == null) return;

		if (Std.isOfType(FlxG.scaleMode, FunkinRatioScaleMode)) savedScaleMode = FlxG.scaleMode;

		installGeometryHook();

		Lib.current.stage.addEventListener(Event.ENTER_FRAME, _ -> apply());

		// 注意：原先这里还挂了一个 postUpdate → forceFullWindow，等于每帧压两次窗口几何。
		// ENTER_FRAME 那次已经在每帧开头压过了，脚本读到的始终是全屏，重复压没有收益，只会多耗。

		// 相机的 scroll 每帧会被 follow（camGame 跟 camFollow）重算，
		// 必须在 FlxG.cameras.update() 之后、渲染之前再写一次，否则缩放后的画面不居中。
		FlxG.signals.postUpdate.add(applyPendingScroll);

		// 出歌/换状态一律还原，避免窗口样子被带回其它界面
		FlxG.signals.preStateSwitch.add(reset);
	}

	/** 注册一个「不要跟着缩小」的相机（hitbox / 十字键 / 暂停键）。 */
	public static function registerExemptCamera(cam:FlxCamera):Void
	{
		if (cam == null || exempt.indexOf(cam) != -1) return;
		exempt.push(cam);
	}

	/**
	 * 模组的 `window.hx` 会把 scaleMode 换成 PixelPerfectScaleMode：那会把整块画布
	 * 缩成一个整数倍的小方块，画布外面露出系统底色（灰边），HUD 相机也会被裁掉
	 * （箭头看不见）。手机上始终用引擎自己的比例模式。
	 */
	static function forceRatioScaleMode():Void
	{
		if (Std.isOfType(FlxG.scaleMode, FunkinRatioScaleMode)) return;
		FlxG.scaleMode = (savedScaleMode != null) ? savedScaleMode : new FunkinRatioScaleMode();
	}

	/** 把真实窗口压回满屏（安卓上这就是「别让画布变小」）。 */
	static function forceFullWindow():Void
	{
		final win = FlxG.stage.window;
		if (win == null) return;

		final bounds = win.display.bounds;
		final w = Std.int(bounds.width > 0 ? bounds.width : win.width);
		final h = Std.int(bounds.height > 0 ? bounds.height : win.height);
		if (w <= 0 || h <= 0) return;

		@:privateAccess
		{
			if (win.__width != w) win.__width = w;
			if (win.__height != h) win.__height = h;
			if (win.__x != 0) win.__x = 0;
			if (win.__y != 0) win.__y = 0;
		}
	}

	/** 还原成铺满屏幕（等价于桌面端窗口回到初始大小）。 */
	public static function reset():Void
	{
		alpha = 1;
		currentScale = 1;
		wantW = 0;
		wantH = 0;
		wantX = 0;
		wantY = 0;
		hasBase = false;
		externalWindowScript = false;
		windowActive = false;
		winX = 0;
		winY = 0;
		winW = 0;
		winH = 0;

		forceRatioScaleMode();
		forceFullWindow();

		if (FlxG.game != null) FlxG.game.alpha = 1;

		restoreAllCameras();
	}

	/** 把「想要的窗口几何」投射到内容相机上。 */
	public static function apply():Void
	{
		installGeometryHook();

		if (FlxG.game == null) return;

		final stage = (Lib.current != null) ? Lib.current.stage : null;
		if (stage == null) return;

		final win = FlxG.stage.window;
		if (win == null) return;

		final bounds = win.display.bounds;
		final dispW = bounds.width > 0 ? bounds.width : stage.stageWidth;
		final dispH = bounds.height > 0 ? bounds.height : stage.stageHeight;
		if (dispW <= 0 || dispH <= 0) return;

		// ① 尺寸/位置只认脚本上报的值（见 noteWindowSize / geometryHook），
		//    原生窗口从头到尾没被改过，读它只会读到满屏。
		forceFullWindow();
		forceRatioScaleMode();

		// 偏移与整体缩放都从文件热读，本帧就用最新值
		loadOffsetFile();

		// ② 缩放：以满屏为 1，再乘 scaleBias 整体微调，手机上下限 [0.1, 1]
		if (wantW <= 0) wantW = dispW;
		if (wantH <= 0) wantH = dispH;
		// 先看脚本是不是真的要变小：满屏时一律按 1 处理，只走 restoreAllCameras，
		// 免得 scaleBias 把正常玩法的画面也缩小。
		var raw = Math.min(wantW / dispW, wantH / dispH);
		if (!Math.isFinite(raw)) raw = 1;
		var s:Float = raw > 0.995 ? 1 : raw * scaleBias;
		if (s > 1) s = 1;
		if (s < 0.1) s = 0.1;
		// 不再量化成 1% 台阶：suki 的 window.hx 是把窗口尺寸按指数缓动逼近目标的，
		// 量化会让它在 0.3 秒里跨几十档，每跨一档画面整体跳一次 —— 这就是「还在抖」。
		// 现在让 s 连续跟随（和桌面端窗口真的在变小时的表现一致），
		// 写入阈值收窄到 0.002 以免每帧都触发相机 setScale。
		if (s >= 0.999) s = 1;

		windowActive = false;

		if (s == 1)
		{
			if (currentScale != 1)
			{
				restoreAllCameras();
				currentScale = 1;
			}
			// 注意：不要在这里 remove backdrop。suki 的窗口尺寸是缓动逼近目标的，
			// s 会在 0.999 上下反复跳，每跳一次就 insert/remove 一回黑底相机，
			// 相机列表疯狂变动 → 整个画面黑掉。黑底留着不动，成本只是一次清屏。
			return;
		}

		// ③ 位置：默认居中 + 手动偏移 offsetX/offsetY，再叠加脚本给的窗口位移（换算到画面坐标）
		//
		// 注意：脚本在同一帧里是「先 setWindowSize、再 setWindowPosition」两次调用，
		// 尺寸那次 apply 时位置还没上报（wantX/wantY 仍是 0）。如果这时就把基准定成 0，
		// 紧接着上报的居中坐标（560/180 这种）会被当成位移整块叠上去，窗口右移、被右边切掉，
		// 表现就是「位置不对、好像被挡住、大小也不对」。所以基准必须等位置真上报过再定。
		var relX:Float = 0;
		var relY:Float = 0;
		if (!hasBase)
		{
			if (wantX != 0 || wantY != 0)
			{
				hasBase = true;
				baseX = wantX;
				baseY = wantY;
			}
		}
		else
		{
			relX = wantX - baseX;
			relY = wantY - baseY;
		}

		final kx = FlxG.width / dispW;
		final ky = FlxG.height / dispH;
		final boxW = FlxG.width * s;
		final boxH = FlxG.height * s;

		var ox = (FlxG.width - boxW) * 0.5 + offsetX + relX * kx;
		var oy = (FlxG.height - boxH) * 0.5 + offsetY + relY * ky;

		// 不夹在屏幕内：suki 的 window.hx 本来就要把窗口移出/移入屏幕，
		// 一旦夹住，脚本的位移演出就被吃掉，表现是「窗口出不了屏幕」。
		// 只有完全离开可视区时才仍然画黑底，不会露残影。

		windowActive = true;
		// 窗口矩形=屏幕正中的 s 倍矩形。这不是近似：flixel 的 zoom 是「以相机中心缩放」
		// （updateInternalSpritePositions: canvas.x = -0.5*width*(scaleX-initialZoom)），
		// 所以 zoom=s 时画面本来就落在正中、边长 s 倍。命中区必须按同一个矩形走。
		winX = (FlxG.width - FlxG.width * s) * 0.5;
		winY = (FlxG.height - FlxG.height * s) * 0.5;
		winW = FlxG.width * s;
		winH = FlxG.height * s;

		ensureBackdrop();
		applyToCameras(s, ox, oy);
		currentScale = s;
	}

	/** camHUD 的引用缓存（避免每帧反射）。 */
	static var hudCam:FlxCamera = null;

	/** 假窗口当前是否生效（触控命中区要跟着窗口矩形走，否则看到的箭头和能按的地方对不上）。 */
	public static var windowActive:Bool = false;
	/** 窗口矩形（FlxG.width/height 逻辑坐标，假窗口未生效时等于全屏）。 */
	public static var winX:Float = 0;
	public static var winY:Float = 0;
	public static var winW:Float = 0;
	public static var winH:Float = 0;

	static function ensureBackdrop():Void
	{
		if (backdrop != null)
		{
			if (FlxG.cameras.list.indexOf(backdrop) == -1) FlxG.cameras.insert(backdrop, 0, false);
			// 只在真的变了才写。cam.width/height 是 set 属性，每帧赋值会走
			// setSize → updateScrollRect → updateInternalSpritePositions → cameraResized，
			// 每帧重排一遍相机的画布/裁剪矩形，纯属白烧 GPU 和 CPU。
			if (backdrop.width != FlxG.width || backdrop.height != FlxG.height)
			{
				backdrop.width = FlxG.width;
				backdrop.height = FlxG.height;
			}
			return;
		}

		backdrop = new FlxCamera(0, 0, FlxG.width, FlxG.height);
		backdrop.bgColor = FlxColor.BLACK;
		backdrop.zoom = 1;
		FlxG.cameras.insert(backdrop, 0, false);
	}

	static function applyToCameras(s:Float, ox:Float, oy:Float):Void
	{
		final list = FlxG.cameras.list;

		for (cam in list.copy())
		{
			if (cam == null || cam == backdrop) continue;
			if (exempt.indexOf(cam) != -1) continue;

			var st = state.get(cam);
			if (st == null)
			{
				st = {
					baseW: cam.width,
					baseH: cam.height,
					baseZ: cam.zoom,
					baseX: cam.x,
					baseY: cam.y,
					appliedW: cam.width,
					appliedH: cam.height,
					appliedZ: cam.zoom,
					baseA: cam.alpha,
					s: 1,
					minX: cam.minScrollX,
					maxX: cam.maxScrollX,
					minY: cam.minScrollY,
					maxY: cam.maxScrollY,
					ox: 0,
					oy: 0
				};
				state.set(cam, st);

				// 解锁 scroll 边界。
				// FlxCamera.update() 每帧无条件跑 updateScroll() → bindScrollPos(scroll)，
				// 一旦脚本/模组给相机设过 setScrollBounds（Psych 里很常见，镜头锁在舞台内），
				// 假窗口算出来的 scroll（-ox/s，量级能到几千）会被每帧夹回边界内，
				// 表现就是「窗口缩了但画面没挪到中间 / 只缩了一半就贴边」。
				// 这里在接管期间清空四处边界，退出时按原样还原。
				if (cam.minScrollX != null || cam.maxScrollX != null || cam.minScrollY != null || cam.maxScrollY != null)
					cam.setScrollBounds(null, null, null, null);

				// 断开跟随：camGame 跟着 camFollow 每帧重算 scroll，
				// 我们的取景值会被它盖掉，两套值交替生效 → 画面一抖一抖。
				// 用反射取当前跟随目标（不同 flixel 版本字段名不一样），再 follow(null) 断开。
				// FlxCamera.follow() 内部就一行 this.target = target，字段名是 target（public）。
				final prev = cam.target;
				if (prev != null) savedFollow.set(cam, prev);
				cam.follow(null);

				// camGame 的 zoom 每帧被 PlayState 的 camZooming 往 defaultCamZoom 拉，
				// 我们写回一次它就改回去，反复触发 set_zoom → setScale → cameraResized 事件，
				// 每帧重建一遍相机的裁剪/内部精灵位置，画面就一抖一抖。
				// 做法：窗口期间关掉 camZooming，并让 defaultCamZoom 等于我们的缩放，
				// lerp 的目标和当前值一致，zoom 就稳定不动，只写一次。
				if (cam == FlxG.camera && FlxG.state != null)
				{
					final cz:Dynamic = Reflect.field(FlxG.state, "camZooming");
					if (cz != null)
					{
						savedCamZooming = cz;
						Reflect.setField(FlxG.state, "camZooming", false);
					}
				}
			}

			// 基准必须钉死：PlayState 每帧会把 camGame.zoom 往 defaultCamZoom（≈1）lerp，
			// 一旦把这当成「模组想要的 zoom」反查进 baseZ，缩放就被每帧抵消掉，
			// 表现就是「改 scaleBias 完全看不出大小变化，只有位置跟着动」。
			var newZ = st.baseZ * s;
			// 保护：baseZ 若取到 0 / NaN（相机还没 setSize 完就被接管），
			// newZ 会变成 0，set_zoom(0) 之后整层直接消失 —— 表现就是「假窗口全黑」。
			if (!Math.isFinite(newZ) || newZ <= 0.02) newZ = (s > 0.02) ? s : 0.02;

			// 每台相机用「自己的有效缩放」反算 scroll，不能所有相机共用一个 -ox/s。
			// 原因：camGame 的 zoom 是歌里定的 defaultCamZoom（常见 0.9~1.0），
			// camHUD 的是 1，两者跨距不同。共用 -ox/s 时，
			// camGame 的世界原点会落在 ox*baseZ 而不是 ox，
			// 屏幕位置 = (world + ox/s) * baseZ * s = world*baseZ*s + ox*baseZ，
			// 也就是整层内容相对窗口左上角缩了 baseZ 倍 —— 背景、人物、HUD 各偏各的，
			// 看起来就是「分成三层没对齐」。改成把窗口左上角交给相机、由它按自己当前 zoom 反算，
			// 每层的世界原点就都精确落在 (ox, oy)。
			// 位移一律为 0，窗口居中。
			// 脚本给的 ox/oy 是桌面像素（窗口左上角），手机屏宽根本不是一个量级，
			// 拿它当平移量补下去就是「内容被推出屏幕」——整屏黑、只留右边一条窄带就是这么来的。
			// 而 zoom 本身已经以中心缩放，居中不需要任何平移。
			st.ox = 0;
			st.oy = 0;

			// 内容相机（WindowCamera）把取景直接交给相机自身 update()：
			// 它每帧先写 zoom/scroll 再渲染，不存在「PlayState 写一次、我们抢回一次」的交替。
			// scroll.x = -ox/newZ 让世界原点正好落在窗口左上角 (ox, oy)。
			if (Std.isOfType(cam, WindowCamera))
			{
				final wc:WindowCamera = cast cam;
				wc.fwActive = true;
				wc.fwZoom = newZ;
				// PlayState 的 zoom lerp 靶子同步成我们的值，别让它在我们不接管时往回拉
				if (cam == FlxG.camera && FlxG.state != null) Reflect.setField(FlxG.state, "defaultCamZoom", newZ);
				// 不传位移：WindowCamera 接管期间只写 zoom，scroll / x / y 一个都不碰。
				wc.fwShiftX = 0;
				wc.fwShiftY = 0;
				// HUD 层单独走相机坐标平移（元素是 scrollFactor=0），否则整层不跟着窗口走。
				// 引用缓存起来：每帧对每台相机做一次 Reflect.field 在手机上不便宜。
				if (hudCam == null || FlxG.cameras.list.indexOf(hudCam) == -1)
					hudCam = (FlxG.state != null) ? Reflect.field(FlxG.state, "camHUD") : null;
				wc.fwUseCamXY = (hudCam != null && cam == hudCam);
				st.s = s;
				st.appliedZ = newZ;
				st.appliedW = cam.width;
				st.appliedH = cam.height;
				continue;
			}

			// 其它相机（模组自己 new 的）仍走「宁可保守」的旧路径。
			// 只在真的有差别时写：每写一次都会走 set_zoom → setScale → cameraResized，
			// 每帧写就是每帧重建相机，画面会抖。
			if (Math.abs(cam.zoom - newZ) > 0.002) cam.zoom = newZ;

			// 视口宽高与 cam.x/y 一个都不动。
			// 改 cam.width/height 会让相机的画布和裁剪矩形对不上，
			// 画面只画得出一部分——「窗口缺了一块」就是这么来的。
			// 平移改用 scroll：zoom 缩小后世界在屏幕上变小，
			// scroll 把世界原点挪到窗口左上角 ox/oy 即可，视口保持满屏不会裁。
			// 让 PlayState 的 zoom lerp 目标也等于我们的值（靶子就是我们的值，就不再往回拉）
			if (cam == FlxG.camera && FlxG.state != null) Reflect.setField(FlxG.state, "defaultCamZoom", newZ);

			pendingZoom.set(cam, newZ);
			st.s = s;
			st.appliedZ = newZ;
			st.appliedW = cam.width;
			st.appliedH = cam.height;
		}

		applyPendingScroll();
	}

	static function restoreAllCameras():Void
	{
		if (state == null) return;

		for (cam in state.keys())
		{
			final st = state.get(cam);
			if (cam == null || st == null) continue;

			if (Std.isOfType(cam, WindowCamera))
			{
				final wc:WindowCamera = cast cam;
				wc.fwActive = false;
				wc.fwZoom = 0;
			}

			cam.zoom = st.baseZ;
			cam.width = Math.round(st.baseW);
			cam.height = Math.round(st.baseH);
			cam.x = st.baseX;
			cam.y = st.baseY;

			if (st.minX != null || st.maxX != null || st.minY != null || st.maxY != null)
				cam.setScrollBounds(st.minX, st.maxX, st.minY, st.maxY);

			final f:Dynamic = savedFollow.get(cam);
			if (f != null)
			{
				cam.follow(cast f);
				savedFollow.remove(cam);
			}
			// 相机 alpha 不恢复：Suki 自己用 camHUD.alpha 做演出，我们覆盖就是全黑
		}

		pendingZoom.clear();
		state.clear();

		if (savedCamZooming != null && FlxG.state != null)
		{
			Reflect.setField(FlxG.state, "camZooming", savedCamZooming);
			savedCamZooming = null;
		}
		exempt = exempt.filter(cam -> cam != null && FlxG.cameras.list.indexOf(cam) != -1);
	}
}

private typedef CamState =
{
	var baseW:Float;
	var baseH:Float;
	var baseZ:Float;
	var baseX:Float;
	var baseY:Float;
	var appliedW:Int;
	var appliedH:Int;
	var appliedZ:Float;
	var baseA:Float;
	var s:Float;
	var minX:Null<Float>;
	var maxX:Null<Float>;
	var minY:Null<Float>;
	var maxY:Null<Float>;
	/** 窗口左上角的屏幕位置（这台相机按自己的 zoom 反算 scroll 用）。 */
	var ox:Float;
	var oy:Float;
}
#end

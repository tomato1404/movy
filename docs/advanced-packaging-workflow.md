# Advanced Packaging 复刻流程

这个项目现在包含两个互补的实现：

- `src/examples/demo/advanced-packaging.js`：Movy 教学版动画，演示 PCB、ABF、中介层、微凸点、TSV、双芯粒、HBM 和散热盖的层级关系。
- `tools/blender/advanced_packaging.py`：Blender 建模和渲染脚本，生成同一结构的产品级爆炸视图，并包含镜头关键帧。

## 当前镜头范围

1. 合拢的封装主体进入画面。
2. PCB、ABF、硅中介层、计算层和散热盖展开。
3. 铜线路、微凸点和 TSV 作为垂直与水平互联细节出现。
4. 镜头推进到双芯粒与 HBM 区域。

## 运行 Movy 教学版

在仓库根目录启动开发服务：

```powershell
npm run dev
```

然后打开：

```text
http://127.0.0.1:8080/?file=examples/demo/advanced-packaging.js
```

这个示例重点演示层级关系和时间轴，不追求最终视频的真实材质。

## 运行 Blender 建模版

使用 Blender 无界面生成 `.blend` 和一张预览图：

```powershell
blender --background --python tools/blender/advanced_packaging.py
```

默认输出到系统临时目录。指定输出目录：

```powershell
blender --background --python tools/blender/advanced_packaging.py -- --output-dir assets\advanced-packaging
```

渲染完整动画为 MP4：

```powershell
blender --background --python tools/blender/advanced_packaging.py -- --output-dir assets\advanced-packaging --render-animation
```

Blender 版本使用 Eevee、金属材质、软箱灯光、景深和关键帧爆炸动画。后续可以在 Blender 中替换为真实芯片模型、增加铜线路 Geometry Nodes、调整材质，再渲染成最终视频。

## 两者如何配合

1. 先用 Movy 版本确定讲解顺序、镜头位置和动画时间。
2. 在 Blender 中按同样的层级命名建立高质量模型。
3. 将 Blender 的镜头和物体关键帧调整到与 Movy 预演一致。
4. 用 Blender 渲染高质量成片，使用剪辑软件添加旁白和字幕。
5. 如果需要网页交互，再把 Blender 模型导出为 `.gltf`，使用 Movy 的 `add3DModel()` 导入。

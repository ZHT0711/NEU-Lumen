# 校园 3D 数据

地图数据 © [OpenStreetMap 贡献者](https://www.openstreetmap.org/copyright)。本目录的地图子集、衍生数据库与应用内 Campus3D 校园几何数据按 [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/) 提供。项目源代码许可不替代地图数据许可。

| 目录 | 来源 | 局部原点（东经、北纬） |
| --- | --- | --- |
| 浑南 | [NEU-Hunnan-3D 的 ways.json](https://github.com/stephenzhang0529/NEU-Hunnan-3D/blob/58fbea7aceabbf98b109cd95e924e549b5e57fa4/credits/ways.json) · [来源说明](https://github.com/stephenzhang0529/NEU-Hunnan-3D/blob/58fbea7aceabbf98b109cd95e924e549b5e57fa4/credits/OSM.md) | 123.41813, 41.65085 |
| 南湖 | [OSM API 校区范围](https://api.openstreetmap.org/api/0.6/map?bbox=123.4052,41.7587,123.4196,41.7681) 的本地筛选快照，保留轮廓、道路与运动场 | 123.412, 41.7632 |

每行是 way 编号、标签和以米计的二维坐标，向东为正 X，向北为正 Y。楼门及建筑匹配依据 [入口配准表](../campus-entrance-alignment.json)。建筑与机器人按连接处区分两翼。化学 A/B 和理学院/自动化保留共用轮廓。材料馆只有参考楼门位置。模型省略细碎路面，部分道路宽度与建筑高度为示意值。教学楼用 Pathly 目录中最高层号估计高度。模型不能用于测距或判断实际通行情况。

楼内每段使用 Pathly 原图自身的百分比坐标。Sculta 制作的楼板随图像比例调整，过渡段标注楼梯或电梯。楼层图没有统一的地理配准，层间间隔和虚线只为便于阅读。

## 复现

应用直接使用仓库内的几何数据，常规构建无需运行以下命令。再生成时在仓库根目录使用 Python 3.11+、Shapely 2.1.2 和 Sculta 0.4.6。若需要更新南湖数据，可先运行 `python scripts/build_campus_3d.py extract <map.osm>`，保留现有快照时跳过该步。

```sh
python scripts/build_campus_3d.py prepare
mkdir -p build/models
for site in nanhu hunnan floor
do
  sculta eval --strict --critique --scene --out "build/models/$site.obj" --render "build/models/$site.png" "data/campus-3d/$site.sculta"
done
python scripts/build_campus_3d.py pack build/models
```

检查三份预览和所有实体的封闭性、非流形边及尺寸。打包脚本核验 OBJ 的双向边、立面与顶点数量，按轮廓环及上下高度无损保存 Sculta 挤出体。iOS 的正交相机在本机投影这些数据，不需要下载在线 3D 模型。

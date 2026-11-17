import QtQuick
import QtQuick.Layouts
import Halo
import "Style.js" as S
import "Format.js" as F

Panel {
    id: root
    property var host
    readonly property var gpu: host && host.sample.gpu ? host.sample.gpu : ({})
    readonly property var hello: host ? host.hello : ({})

    title: hello.gpu_name ? qsTr("GPU · %1").arg(hello.gpu_name) : qsTr("GPU")
    value: F.pct(gpu.busy)
    valueColor: S.gpu

    ColumnLayout {
        anchors.fill: parent
        spacing: 9

        Graph {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 80
            values: root.host ? root.host.gpuHistory : []
            color: S.gpu
        }

        Meter {
            label: qsTr("Shader clock")
            value: root.hello.gpu_max_mhz ? qsTr("%1 / %2").arg(F.num(root.gpu.mhz)).arg(F.mhz(root.hello.gpu_max_mhz)) : F.mhz(root.gpu.mhz)
            fraction: root.hello.gpu_max_mhz ? (root.gpu.mhz || 0) / root.hello.gpu_max_mhz : -1
            color: S.gpu
        }
        Meter {
            label: qsTr("Temperature")
            value: F.temp(root.gpu.temp_c)
            fraction: (root.gpu.temp_c || 0) / 100
            color: root.gpu.temp_c > 90 ? S.bad : S.gpu
        }
        Meter {
            label: qsTr("Graphics power")
            value: F.watts(root.gpu.gfx_w)
            fraction: root.gpu.socket_w ? (root.gpu.gfx_w || 0) / root.gpu.socket_w : -1
            color: S.gpu
        }
        Meter {
            label: qsTr("Media engine")
            value: F.pct(root.gpu.media)
            fraction: (root.gpu.media || 0) / 100
            color: S.vram
        }
        Meter {
            label: qsTr("Memory traffic")
            value: root.gpu.dram_read_mbs === null || root.gpu.dram_read_mbs === undefined ? "—"
                 : qsTr("R %1  W %2 GB/s").arg(F.num(root.gpu.dram_read_mbs / 1000, 1)).arg(F.num(root.gpu.dram_write_mbs / 1000, 1))
            // LPDDR5X-8000 on a 256-bit bus peaks near 256 GB/s.
            fraction: ((root.gpu.dram_read_mbs || 0) + (root.gpu.dram_write_mbs || 0)) / 256000
            color: S.cpu
        }
    }
}

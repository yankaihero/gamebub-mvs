import chisel3._
import net.gamebub.framework.Core
import net.gamebub.framework.interface._

class MvsCore extends Module with Core {
  // Neo Geo MVS native refresh rate: 24MHz / (384 * 264 * 4) = 59.1856 Hz
  val mvsFramePeriod = 1.0 / 59.1856
  val (displayClockMin, _) = ClocksV0.getClockDisplayHz(mvsFramePeriod)

  val io = IO(new Bundle {
    val clocks = new ClocksV0(
      clockSystemHz = 48_000_000,
      clockDisplayHz = displayClockMin,
      clockSpiHz = 192_000_000
    )
    val video = new VideoV0(
      videoWidth = 320,
      videoHeight = 224,
      colorDepthR = 5,
      colorDepthG = 5,
      colorDepthB = 5,
      framePeriod = mvsFramePeriod
    )
    val host  = new HostV0()
    val audio = new AudioV0()
    val input = new InputBasicV0()
    val sdram = new SdramV0(chips = 2)
    val sram  = new SramV0()
  })

  bindExtModule("mvs_gamebub_top", io)
}

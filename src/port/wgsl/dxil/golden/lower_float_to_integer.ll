; entry main (compute)
define void @main() {
bb0:
  %0 = fcmp oeq float 0, 0
  %1 = call float @dx.op.binary.f32(i32 35, float 0, float -2147483600)
  %2 = call float @dx.op.binary.f32(i32 36, float %1, float 2147483500)
  %3 = fptosi float %2 to i32
  %4 = fcmp oge float 0, 2147483600
  %5 = select i1 %4, i32 2147483647, i32 %3
  %6 = fcmp oeq float 0, 0
  %7 = call float @dx.op.binary.f32(i32 35, float 0, float 0)
  %8 = call float @dx.op.binary.f32(i32 36, float %7, float 4294967000)
  %9 = fptoui float %8 to i32
  %10 = fcmp oge float 0, 4294967300
  %11 = select i1 %10, i32 -1, i32 %9
  %12 = fcmp oeq float 0, 0
  %13 = fcmp oeq float 0, 0
  %14 = call float @dx.op.binary.f32(i32 35, float 0, float -2147483600)
  %15 = call float @dx.op.binary.f32(i32 36, float %14, float 2147483500)
  %16 = call float @dx.op.binary.f32(i32 35, float 0, float -2147483600)
  %17 = call float @dx.op.binary.f32(i32 36, float %16, float 2147483500)
  %18 = fptosi float %15 to i32
  %19 = fptosi float %17 to i32
  %20 = fcmp oge float 0, 2147483600
  %21 = fcmp oge float 0, 2147483600
  %22 = select i1 %20, i32 2147483647, i32 %18
  %23 = select i1 %21, i32 2147483647, i32 %19
  ret void
}

declare float @dx.op.binary.f32(i32, float, float) #0

attributes #0 = { nounwind readnone }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!13}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 4
!9 = !{!0, !0, !0}
!10 = !{!8, !9}
!11 = void ()* @main
!12 = !"main"
!13 = !{!11, !12, null, null, !10}

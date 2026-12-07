; entry main (compute)
define void @main() {
bb0:
  %0 = sitofp i32 0 to float
  %1 = fadd float 0, 1
  %2 = fadd float 0, 1
  %3 = fcmp oeq float 0, 0
  %4 = fcmp oeq float 0, 0
  %5 = call float @dx.op.binary.f32(i32 35, float 0, float -2147483600)
  %6 = call float @dx.op.binary.f32(i32 36, float %5, float 2147483500)
  %7 = call float @dx.op.binary.f32(i32 35, float 0, float -2147483600)
  %8 = call float @dx.op.binary.f32(i32 36, float %7, float 2147483500)
  %9 = fptosi float %6 to i32
  %10 = fptosi float %8 to i32
  %11 = fcmp oge float 0, 2147483600
  %12 = fcmp oge float 0, 2147483600
  %13 = select i1 %11, i32 2147483647, i32 %9
  %14 = select i1 %12, i32 2147483647, i32 %10
  %15 = fcmp oeq float 0, 0
  %16 = call float @dx.op.binary.f32(i32 35, float 0, float 0)
  %17 = call float @dx.op.binary.f32(i32 36, float %16, float 4294967000)
  %18 = fptoui float %17 to i32
  %19 = fcmp oge float 0, 4294967300
  %20 = select i1 %19, i32 -1, i32 %18
  %21 = add i32 0, %20
  %22 = sitofp i32 0 to float
  %23 = fadd float %22, 1
  %24 = icmp ne i32 0, 0
  %25 = fadd float 0, 0
  %26 = fadd float %25, 0
  %27 = fadd float %26, 0
  %28 = fadd float %27, 0
  %29 = fadd float %28, %2
  %30 = sitofp i32 %13 to float
  %31 = fadd float %29, %30
  %32 = uitofp i32 %21 to float
  %33 = fadd float %31, %32
  %34 = fadd float %33, %23
  %35 = select i1 %24, float 1, float 0
  %36 = fadd float %34, %35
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

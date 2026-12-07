; entry main (compute)
define void @main() {
bb0:
  %0 = fadd float 0, 1
  %1 = fmul float 2, 0
  %2 = add i32 4, 1
  %3 = fadd float 108, 0
  %4 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 1)
  %5 = icmp eq i32 %4, 0
  %6 = select i1 %5, float 1.5, float 2.5
  %7 = icmp sgt i32 0, 0
  %8 = select i1 %7, i32 2, i32 1
  %9 = fadd float %0, %1
  %10 = sitofp i32 %2 to float
  %11 = fadd float %9, %10
  %12 = fadd float %11, %3
  %13 = fadd float %12, %6
  %14 = sitofp i32 %8 to float
  %15 = fadd float %13, %14
  %16 = call float @dx.op.unary.f32(i32 23, float 0)
  %17 = fmul float 2, %16
  %18 = call float @dx.op.unary.f32(i32 21, float %17)
  %19 = fadd float %15, %18
  %20 = call float @dx.op.binary.f32(i32 35, float 0, float 0)
  %21 = fadd float %19, %20
  ret void
}

declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare float @dx.op.unary.f32(i32, float) #0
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

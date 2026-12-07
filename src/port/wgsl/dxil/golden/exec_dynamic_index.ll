; entry main (compute)
define void @main() {
bb0:
  %0 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 3)
  %1 = icmp eq i32 %0, 2
  %2 = select i1 %1, float 30, float 40
  %3 = icmp eq i32 %0, 1
  %4 = select i1 %3, float 20, float %2
  %5 = icmp eq i32 %0, 0
  %6 = select i1 %5, float 10, float %4
  %7 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 3)
  %8 = icmp eq i32 %7, 2
  %9 = select i1 %8, float 30, float 40
  %10 = icmp eq i32 %7, 1
  %11 = select i1 %10, float 20, float %9
  %12 = icmp eq i32 %7, 0
  %13 = select i1 %12, float 10, float %11
  %14 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 2)
  %15 = icmp eq i32 %14, 1
  %16 = icmp eq i32 %14, 0
  %17 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 2)
  %18 = icmp eq i32 %17, 1
  %19 = icmp eq i32 %17, 0
  %20 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 2)
  %21 = icmp eq i32 %20, 1
  %22 = icmp eq i32 %20, 0
  %23 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 1)
  %24 = icmp eq i32 %23, 0
  %25 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 3)
  %26 = icmp eq i32 %25, 2
  %27 = icmp eq i32 %25, 1
  %28 = icmp eq i32 %25, 0
  %29 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 1)
  %30 = icmp eq i32 %29, 0
  %31 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 1)
  %32 = icmp eq i32 %31, 0
  %33 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 1)
  %34 = icmp eq i32 %33, 0
  ret void
}

declare i32 @dx.op.binary.i32(i32, i32, i32) #0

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

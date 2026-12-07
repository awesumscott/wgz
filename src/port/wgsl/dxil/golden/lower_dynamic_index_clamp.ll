; entry main (compute)
define void @main() {
bb0:
  %0 = alloca [3 x i32], align 4
  %1 = alloca [3 x i32], align 4
  %2 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 0
  store i32 10, i32* %2, align 4
  %3 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 1
  store i32 20, i32* %3, align 4
  %4 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 2
  store i32 30, i32* %4, align 4
  %5 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 2)
  %6 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 %5
  %7 = load i32, i32* %6, align 4
  %8 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 2)
  %9 = icmp eq i32 %8, 1
  %10 = select i1 %9, float 2, float 3
  %11 = icmp eq i32 %8, 0
  %12 = select i1 %11, float 1, float %10
  %13 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 2)
  %14 = icmp eq i32 %13, 1
  %15 = select i1 %14, float 2, float 3
  %16 = icmp eq i32 %13, 0
  %17 = select i1 %16, float 1, float %15
  %18 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 1)
  %19 = icmp eq i32 %18, 0
  %20 = select i1 %19, float 1, float 3
  %21 = select i1 %19, float 2, float 4
  %22 = getelementptr [3 x i32], [3 x i32]* %1, i32 0, i32 0
  store i32 0, i32* %22, align 4
  %23 = getelementptr [3 x i32], [3 x i32]* %1, i32 0, i32 1
  store i32 0, i32* %23, align 4
  %24 = getelementptr [3 x i32], [3 x i32]* %1, i32 0, i32 2
  store i32 0, i32* %24, align 4
  %25 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 2)
  %26 = getelementptr [3 x i32], [3 x i32]* %1, i32 0, i32 %25
  store i32 5, i32* %26, align 4
  %27 = getelementptr [3 x i32], [3 x i32]* %1, i32 0, i32 2
  %28 = load i32, i32* %27, align 4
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

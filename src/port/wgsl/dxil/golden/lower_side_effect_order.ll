; entry main (compute)
define void @main() {
bb0:
  %0 = alloca [4 x i32], align 4
  %1 = getelementptr [4 x i32], [4 x i32]* %0, i32 0, i32 0
  store i32 0, i32* %1, align 4
  %2 = getelementptr [4 x i32], [4 x i32]* %0, i32 0, i32 1
  store i32 0, i32* %2, align 4
  %3 = getelementptr [4 x i32], [4 x i32]* %0, i32 0, i32 2
  store i32 0, i32* %3, align 4
  %4 = getelementptr [4 x i32], [4 x i32]* %0, i32 0, i32 3
  store i32 0, i32* %4, align 4
  %5 = mul i32 0, 10
  %6 = add i32 %5, 1
  %7 = call i32 @dx.op.binary.i32(i32 40, i32 2, i32 3)
  %8 = mul i32 %6, 10
  %9 = add i32 %8, 2
  %10 = getelementptr [4 x i32], [4 x i32]* %0, i32 0, i32 %7
  store i32 9, i32* %10, align 4
  %11 = mul i32 %9, 10
  %12 = add i32 %11, 1
  %13 = add i32 5, 2
  %14 = getelementptr [4 x i32], [4 x i32]* %0, i32 0, i32 0
  store i32 %13, i32* %14, align 4
  %15 = mul i32 %12, 10
  %16 = add i32 %15, 3
  %17 = icmp ugt i32 1, 0
  br i1 %17, label bb1, label bb2
bb1:
  %18 = mul i32 %16, 10
  %19 = add i32 %18, 1
  %20 = icmp ugt i32 2, 0
  br label bb2
bb2:
  %21 = phi i1 [ %17, bb0 ], [ %20, bb1 ]
  %22 = phi i32 [ %16, bb0 ], [ %19, bb1 ]
  %23 = xor i1 %21, true
  br i1 %23, label bb3, label bb4
bb3:
  %24 = mul i32 %22, 10
  %25 = add i32 %24, 2
  %26 = icmp ugt i32 9, 0
  br label bb4
bb4:
  %27 = phi i1 [ %21, bb2 ], [ %26, bb3 ]
  %28 = phi i32 [ %22, bb2 ], [ %25, bb3 ]
  %29 = mul i32 %28, 10
  %30 = add i32 %29, 3
  %31 = icmp ugt i32 1, 5
  br i1 %31, label bb5, label bb6
bb5:
  %32 = mul i32 %30, 10
  %33 = add i32 %32, 1
  %34 = icmp ugt i32 2, 0
  br label bb6
bb6:
  %35 = phi i1 [ %31, bb4 ], [ %34, bb5 ]
  %36 = phi i32 [ %30, bb4 ], [ %33, bb5 ]
  %37 = xor i1 %35, true
  br i1 %37, label bb7, label bb8
bb7:
  %38 = mul i32 %36, 10
  %39 = add i32 %38, 2
  %40 = icmp ugt i32 9, 0
  br label bb8
bb8:
  %41 = phi i1 [ %35, bb6 ], [ %40, bb7 ]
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

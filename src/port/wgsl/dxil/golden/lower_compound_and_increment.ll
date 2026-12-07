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
  %5 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 3)
  %6 = getelementptr [4 x i32], [4 x i32]* %0, i32 0, i32 %5
  %7 = load i32, i32* %6, align 4
  %8 = add i32 %7, 2
  %9 = getelementptr [4 x i32], [4 x i32]* %0, i32 0, i32 %5
  store i32 %8, i32* %9, align 4
  %10 = add i32 0, 1
  %11 = call i32 @dx.op.binary.i32(i32 40, i32 %10, i32 3)
  %12 = getelementptr [4 x i32], [4 x i32]* %0, i32 0, i32 %11
  %13 = load i32, i32* %12, align 4
  %14 = shl i32 %13, 1
  %15 = getelementptr [4 x i32], [4 x i32]* %0, i32 0, i32 %11
  store i32 %14, i32* %15, align 4
  %16 = add i32 0, 1
  %17 = fmul float 0, 2
  %18 = fmul float 0, 2
  %19 = fmul float 0, 2
  %20 = fsub float %18, 1
  %21 = sub i32 3, 1
  %22 = or i32 %21, 4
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

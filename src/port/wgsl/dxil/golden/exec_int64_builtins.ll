; entry main (compute)
define void @main() {
bb0:
  %0 = sub i64 0, 0
  %1 = call i64 @dx.op.binary.i64(i32 37, i64 0, i64 %0)
  %2 = call i64 @dx.op.binary.i64(i32 38, i64 0, i64 0)
  %3 = call i64 @dx.op.binary.i64(i32 39, i64 0, i64 0)
  %4 = call i64 @dx.op.binary.i64(i32 37, i64 0, i64 0)
  %5 = call i64 @dx.op.binary.i64(i32 38, i64 %4, i64 0)
  %6 = call i64 @dx.op.binary.i64(i32 39, i64 0, i64 0)
  %7 = call i64 @dx.op.binary.i64(i32 40, i64 %6, i64 0)
  %8 = mul i64 0, 0
  %9 = mul i64 0, 0
  %10 = add i64 %8, %9
  %11 = mul i64 0, 0
  %12 = mul i64 0, 0
  %13 = add i64 %11, %12
  %14 = mul i64 0, 0
  %15 = add i64 %13, %14
  %16 = call i64 @dx.op.binary.i64(i32 37, i64 0, i64 0)
  %17 = call i64 @dx.op.binary.i64(i32 37, i64 0, i64 0)
  %18 = sub i64 0, 0
  %19 = call i64 @dx.op.binary.i64(i32 37, i64 0, i64 %18)
  %20 = sub i64 0, 0
  %21 = call i64 @dx.op.binary.i64(i32 37, i64 0, i64 %20)
  %22 = sub i64 0, 0
  %23 = call i64 @dx.op.binary.i64(i32 37, i64 0, i64 %22)
  ret void
}

declare i64 @dx.op.binary.i64(i32, i64, i64) #0

attributes #0 = { nounwind readnone }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!14}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i64 1048576
!9 = i32 4
!10 = !{!0, !0, !0}
!11 = !{!1, !8, !9, !10}
!12 = void ()* @main
!13 = !"main"
!14 = !{!12, !13, null, null, !11}

; entry main (compute)
define void @main() {
bb0:
  %0 = sub i32 0, 0
  %1 = call i32 @dx.op.binary.i32(i32 37, i32 0, i32 %0)
  %2 = sub i32 0, 0
  %3 = call i32 @dx.op.binary.i32(i32 37, i32 0, i32 %2)
  %4 = sub i32 0, 0
  %5 = call i32 @dx.op.binary.i32(i32 37, i32 0, i32 %4)
  %6 = sub i32 0, 0
  %7 = call i32 @dx.op.binary.i32(i32 37, i32 0, i32 %6)
  %8 = call i32 @dx.op.binary.i32(i32 38, i32 0, i32 0)
  %9 = call i32 @dx.op.binary.i32(i32 37, i32 0, i32 0)
  %10 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 0)
  %11 = call i32 @dx.op.binary.i32(i32 39, i32 0, i32 0)
  %12 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 0)
  %13 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 0)
  %14 = call i32 @dx.op.binary.i32(i32 37, i32 0, i32 0)
  %15 = call i32 @dx.op.binary.i32(i32 37, i32 0, i32 0)
  %16 = call i32 @dx.op.binary.i32(i32 38, i32 0, i32 0)
  %17 = call i32 @dx.op.binary.i32(i32 38, i32 0, i32 0)
  %18 = call i32 @dx.op.binary.i32(i32 39, i32 0, i32 0)
  %19 = call i32 @dx.op.binary.i32(i32 39, i32 0, i32 0)
  %20 = call i32 @dx.op.binary.i32(i32 37, i32 0, i32 0)
  %21 = call i32 @dx.op.binary.i32(i32 38, i32 %20, i32 0)
  %22 = call i32 @dx.op.binary.i32(i32 39, i32 0, i32 0)
  %23 = call i32 @dx.op.binary.i32(i32 40, i32 %22, i32 0)
  %24 = call i32 @dx.op.binary.i32(i32 37, i32 0, i32 0)
  %25 = call i32 @dx.op.binary.i32(i32 38, i32 %24, i32 0)
  %26 = call i32 @dx.op.binary.i32(i32 37, i32 0, i32 0)
  %27 = call i32 @dx.op.binary.i32(i32 38, i32 %26, i32 0)
  %28 = call i32 @dx.op.binary.i32(i32 37, i32 0, i32 0)
  %29 = call i32 @dx.op.binary.i32(i32 38, i32 %28, i32 0)
  %30 = call i32 @dx.op.binary.i32(i32 39, i32 0, i32 0)
  %31 = call i32 @dx.op.binary.i32(i32 40, i32 %30, i32 0)
  %32 = call i32 @dx.op.binary.i32(i32 39, i32 0, i32 0)
  %33 = call i32 @dx.op.binary.i32(i32 40, i32 %32, i32 0)
  %34 = call i32 @dx.op.binary.i32(i32 39, i32 0, i32 0)
  %35 = call i32 @dx.op.binary.i32(i32 40, i32 %34, i32 0)
  %36 = mul i32 0, 0
  %37 = mul i32 0, 0
  %38 = add i32 %36, %37
  %39 = mul i32 0, 0
  %40 = add i32 %38, %39
  %41 = mul i32 0, 0
  %42 = mul i32 0, 0
  %43 = add i32 %41, %42
  %44 = mul i32 0, 0
  %45 = mul i32 0, 0
  %46 = add i32 %44, %45
  %47 = mul i32 0, 0
  %48 = add i32 %46, %47
  %49 = mul i32 0, 0
  %50 = add i32 %48, %49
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

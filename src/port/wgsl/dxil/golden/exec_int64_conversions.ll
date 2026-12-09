; entry main (compute)
define void @main() {
bb0:
  %0 = sext i32 0 to i64
  %1 = zext i32 0 to i64
  %2 = sext i32 0 to i64
  %3 = zext i32 0 to i64
  %4 = trunc i64 0 to i32
  %5 = trunc i64 0 to i32
  %6 = trunc i64 0 to i32
  %7 = trunc i64 0 to i32
  %8 = sitofp i64 0 to float
  %9 = uitofp i64 0 to float
  %10 = fcmp oeq float 0, 0
  %11 = call float @dx.op.binary.f32(i32 35, float 0, float -9223372000000000000)
  %12 = call float @dx.op.binary.f32(i32 36, float %11, float 9223371500000000000)
  %13 = fptosi float %12 to i64
  %14 = fcmp oge float 0, 9223372000000000000
  %15 = select i1 %14, i64 9223372036854775807, i64 %13
  %16 = fcmp oeq float 0, 0
  %17 = call float @dx.op.binary.f32(i32 35, float 0, float 0)
  %18 = call float @dx.op.binary.f32(i32 36, float %17, float 18446743000000000000)
  %19 = fptoui float %18 to i64
  %20 = fcmp oge float 0, 18446744000000000000
  %21 = select i1 %20, i64 -1, i64 %19
  %22 = icmp ne i64 0, 0
  %23 = icmp ne i64 0, 0
  %24 = zext i1 false to i64
  %25 = zext i1 false to i64
  %26 = sext i32 0 to i64
  %27 = sext i32 0 to i64
  %28 = fcmp oeq float 0, 0
  %29 = fcmp oeq float 0, 0
  %30 = call float @dx.op.binary.f32(i32 35, float 0, float 0)
  %31 = call float @dx.op.binary.f32(i32 36, float %30, float 18446743000000000000)
  %32 = call float @dx.op.binary.f32(i32 35, float 0, float 0)
  %33 = call float @dx.op.binary.f32(i32 36, float %32, float 18446743000000000000)
  %34 = fptoui float %31 to i64
  %35 = fptoui float %33 to i64
  %36 = fcmp oge float 0, 18446744000000000000
  %37 = fcmp oge float 0, 18446744000000000000
  %38 = select i1 %36, i64 -1, i64 %34
  %39 = select i1 %37, i64 -1, i64 %35
  %40 = trunc i64 0 to i32
  %41 = trunc i64 0 to i32
  %42 = sext i32 0 to i64
  %43 = add i64 5000000000, %42
  ret void
}

declare float @dx.op.binary.f32(i32, float, float) #0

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

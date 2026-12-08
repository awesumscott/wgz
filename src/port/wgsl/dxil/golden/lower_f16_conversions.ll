; entry main (compute)
define void @main() {
bb0:
  %0 = fpext half 0 to float
  %1 = fcmp oeq float %0, %0
  %2 = select i1 %1, float %0, float 0
  %3 = call float @dx.op.binary.f32(i32 35, float %2, float -2147483600)
  %4 = call float @dx.op.binary.f32(i32 36, float %3, float 2147483500)
  %5 = fptosi float %4 to i32
  %6 = fcmp oge float %2, 2147483600
  %7 = select i1 %6, i32 2147483647, i32 %5
  %8 = fpext half 0 to float
  %9 = fcmp oeq float %8, %8
  %10 = select i1 %9, float %8, float 0
  %11 = call float @dx.op.binary.f32(i32 35, float %10, float 0)
  %12 = call float @dx.op.binary.f32(i32 36, float %11, float 4294967000)
  %13 = fptoui float %12 to i32
  %14 = fcmp oge float %10, 4294967300
  %15 = select i1 %14, i32 -1, i32 %13
  %16 = fptrunc float 0 to half
  %17 = fpext half 0 to float
  %18 = sitofp i32 0 to half
  %19 = uitofp i32 0 to half
  %20 = select i1 false, half 1, half 0
  %21 = fcmp une half 0, 0
  %22 = uitofp i32 0 to half
  %23 = uitofp i32 0 to half
  %24 = fpext half 0 to float
  %25 = fpext half 0 to float
  %26 = fpext half 0 to float
  %27 = fcmp oeq float %24, %24
  %28 = fcmp oeq float %25, %25
  %29 = fcmp oeq float %26, %26
  %30 = select i1 %27, float %24, float 0
  %31 = select i1 %28, float %25, float 0
  %32 = select i1 %29, float %26, float 0
  %33 = call float @dx.op.binary.f32(i32 35, float %30, float -2147483600)
  %34 = call float @dx.op.binary.f32(i32 36, float %33, float 2147483500)
  %35 = call float @dx.op.binary.f32(i32 35, float %31, float -2147483600)
  %36 = call float @dx.op.binary.f32(i32 36, float %35, float 2147483500)
  %37 = call float @dx.op.binary.f32(i32 35, float %32, float -2147483600)
  %38 = call float @dx.op.binary.f32(i32 36, float %37, float 2147483500)
  %39 = fptosi float %34 to i32
  %40 = fptosi float %36 to i32
  %41 = fptosi float %38 to i32
  %42 = fcmp oge float %30, 2147483600
  %43 = fcmp oge float %31, 2147483600
  %44 = fcmp oge float %32, 2147483600
  %45 = select i1 %42, i32 2147483647, i32 %39
  %46 = select i1 %43, i32 2147483647, i32 %40
  %47 = select i1 %44, i32 2147483647, i32 %41
  %48 = fptrunc float 0 to half
  %49 = fptrunc float 0 to half
  %50 = fptrunc float 0 to half
  %51 = fptrunc float 0 to half
  %52 = fpext half 0 to float
  %53 = fpext half 0 to float
  %54 = fpext half 0 to float
  %55 = fpext half 0 to float
  %56 = fpext half 0 to float
  %57 = fpext half 0 to float
  %58 = fmul half 0, 2
  %59 = fadd half %58, 0.5
  ret void
}

declare float @dx.op.binary.f32(i32, float, float) #0

attributes #0 = { nounwind readnone }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!15}
!0 = i32 1
!1 = i32 2
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 0
!9 = i64 8388640
!10 = i32 4
!11 = !{!0, !0, !0}
!12 = !{!8, !9, !10, !11}
!13 = void ()* @main
!14 = !"main"
!15 = !{!13, !14, null, null, !12}

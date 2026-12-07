; entry main (compute)
define void @main() {
bb0:
  %0 = alloca [4 x float], align 4
  %1 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 0
  store float 1, float* %1, align 4
  %2 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 1
  store float 2, float* %2, align 4
  %3 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 2
  store float 3, float* %3, align 4
  %4 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 3
  store float 4, float* %4, align 4
  %5 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 2)
  %6 = icmp eq i32 %5, 1
  %7 = select i1 %6, i32 20, i32 30
  %8 = icmp eq i32 %5, 0
  %9 = select i1 %8, i32 10, i32 %7
  %10 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 3)
  %11 = icmp eq i32 %10, 2
  %12 = select i1 %11, float 3, float 4
  %13 = icmp eq i32 %10, 1
  %14 = select i1 %13, float 2, float %12
  %15 = icmp eq i32 %10, 0
  %16 = select i1 %15, float 1, float %14
  %17 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 2)
  %18 = icmp eq i32 %17, 1
  %19 = select i1 %18, float 1, float 0
  %20 = select i1 %18, float 0, float 1
  %21 = icmp eq i32 %17, 0
  %22 = select i1 %21, float 1, float 0
  %23 = select i1 %21, float 0, float %19
  %24 = select i1 %21, float 0, float %20
  %25 = fadd float %16, %22
  %26 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 2)
  %27 = icmp eq i32 %26, 1
  %28 = select i1 %27, float 2, float 3
  %29 = icmp eq i32 %26, 0
  %30 = select i1 %29, float 1, float %28
  %31 = fadd float %25, %30
  %32 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 3)
  %33 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 %32
  %34 = load float, float* %33, align 4
  %35 = fadd float %31, %34
  %36 = sitofp i32 %9 to float
  %37 = fadd float %35, %36
  %38 = fadd float %37, 3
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

; entry main (compute)
define void @main() {
bb0:
  %0 = alloca float, align 4
  %1 = alloca [2 x i32], align 4
  %2 = alloca [3 x i32], align 4
  %3 = alloca [4 x float], align 4
  %4 = alloca float, align 4
  %5 = alloca [2 x i32], align 4
  %6 = alloca [3 x i32], align 4
  %7 = alloca float, align 4
  %8 = alloca [2 x i32], align 4
  %9 = alloca [3 x i32], align 4
  %10 = alloca [4 x float], align 4
  store float 0, float* %0, align 4
  %11 = getelementptr [2 x i32], [2 x i32]* %1, i32 0, i32 0
  store i32 0, i32* %11, align 4
  %12 = getelementptr [2 x i32], [2 x i32]* %1, i32 0, i32 1
  store i32 0, i32* %12, align 4
  %13 = getelementptr [3 x i32], [3 x i32]* %2, i32 0, i32 0
  store i32 0, i32* %13, align 4
  %14 = getelementptr [3 x i32], [3 x i32]* %2, i32 0, i32 1
  store i32 0, i32* %14, align 4
  %15 = getelementptr [3 x i32], [3 x i32]* %2, i32 0, i32 2
  store i32 0, i32* %15, align 4
  %16 = getelementptr [4 x float], [4 x float]* %3, i32 0, i32 0
  store float 0, float* %16, align 4
  %17 = getelementptr [4 x float], [4 x float]* %3, i32 0, i32 1
  store float 0, float* %17, align 4
  %18 = getelementptr [4 x float], [4 x float]* %3, i32 0, i32 2
  store float 0, float* %18, align 4
  %19 = getelementptr [4 x float], [4 x float]* %3, i32 0, i32 3
  store float 0, float* %19, align 4
  store float 0, float* %4, align 4
  %20 = getelementptr [2 x i32], [2 x i32]* %5, i32 0, i32 0
  store i32 0, i32* %20, align 4
  %21 = getelementptr [2 x i32], [2 x i32]* %5, i32 0, i32 1
  store i32 0, i32* %21, align 4
  %22 = getelementptr [3 x i32], [3 x i32]* %6, i32 0, i32 0
  store i32 0, i32* %22, align 4
  %23 = getelementptr [3 x i32], [3 x i32]* %6, i32 0, i32 1
  store i32 0, i32* %23, align 4
  %24 = getelementptr [3 x i32], [3 x i32]* %6, i32 0, i32 2
  store i32 0, i32* %24, align 4
  store float 0, float* %7, align 4
  %25 = getelementptr [2 x i32], [2 x i32]* %8, i32 0, i32 0
  store i32 0, i32* %25, align 4
  %26 = getelementptr [2 x i32], [2 x i32]* %8, i32 0, i32 1
  store i32 0, i32* %26, align 4
  %27 = getelementptr [3 x i32], [3 x i32]* %9, i32 0, i32 0
  store i32 0, i32* %27, align 4
  %28 = getelementptr [3 x i32], [3 x i32]* %9, i32 0, i32 1
  store i32 0, i32* %28, align 4
  %29 = getelementptr [3 x i32], [3 x i32]* %9, i32 0, i32 2
  store i32 0, i32* %29, align 4
  %30 = getelementptr [4 x float], [4 x float]* %10, i32 0, i32 0
  store float 0, float* %30, align 4
  %31 = getelementptr [4 x float], [4 x float]* %10, i32 0, i32 1
  store float 0, float* %31, align 4
  %32 = getelementptr [4 x float], [4 x float]* %10, i32 0, i32 2
  store float 0, float* %32, align 4
  %33 = getelementptr [4 x float], [4 x float]* %10, i32 0, i32 3
  store float 0, float* %33, align 4
  br label bb1
bb1:
  %34 = phi i32 [ 0, bb0 ], [ %40, bb4 ]
  %35 = phi i32 [ 0, bb0 ], [ %39, bb4 ]
  %36 = icmp slt i32 %34, 2
  %37 = xor i1 %36, true
  br i1 %37, label bb2, label bb3
bb2:
  br label bb5
bb3:
  %38 = fadd float 0, 1
  %39 = add i32 %35, %34
  br label bb4
bb4:
  %40 = add i32 %34, 1
  br label bb1
bb5:
  %41 = load float, float* %4, align 4
  %42 = getelementptr [4 x float], [4 x float]* %10, i32 0, i32 2
  %43 = load float, float* %42, align 4
  %44 = fadd float %41, %43
  %45 = getelementptr [4 x float], [4 x float]* %3, i32 0, i32 1
  %46 = load float, float* %45, align 4
  %47 = fadd float %44, %46
  %48 = fadd float %47, 1.5
  ret void
}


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

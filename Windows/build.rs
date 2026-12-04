fn main() {
    // 아이콘과 매니페스트(DPI 인식, 최신 컨트롤 모양)를 exe에 넣는다
    println!("cargo:rerun-if-changed=assets/app.rc");
    println!("cargo:rerun-if-changed=assets/app.manifest");
    println!("cargo:rerun-if-changed=assets/paddesk.ico");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        embed_resource::compile("assets/app.rc", embed_resource::NONE)
            .manifest_required()
            .expect("리소스 컴파일 실패");
    }
}

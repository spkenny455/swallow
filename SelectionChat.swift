import AppKit
import SwiftUI

private struct AttachmentRow: View {
    let attachment: SelectionAttachment
    let enableImage: () -> Void
    var includeDetails: ((Bool) -> Void)?
    @State private var inspecting = false

    var body: some View {
        Button { inspecting.toggle() } label: {
            HStack(spacing:9) {
                ZStack {
                    RoundedRectangle(cornerRadius:7).fill(Color.primary.opacity(0.055))
                    if let image = attachment.image {
                        Image(decorative:image,scale:1).resizable().aspectRatio(contentMode:.fill)
                    } else {
                        Image(systemName:attachment.fileName == nil ? "viewfinder" : "doc.text").font(.system(size:16,weight:.medium)).foregroundStyle(.secondary)
                    }
                }.frame(width:32,height:32).clipShape(RoundedRectangle(cornerRadius:7))
                VStack(alignment:.leading,spacing:2) {
                    Text(attachment.title).font(.system(size:14,weight:.semibold)).lineLimit(2)
                    Text(attachment.fileName == nil ? attachment.app + (attachment.outgoingImage == nil ? " · Selection" : " · Selection + image") : attachment.role).font(.system(size:13)).foregroundStyle(.secondary).lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength:0)
                Image(systemName:"chevron.right").font(.system(size:9,weight:.semibold)).foregroundStyle(.tertiary)
            }.padding(.horizontal,9).padding(.vertical,7).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .background(.white.opacity(0.48),in:RoundedRectangle(cornerRadius:11))
        .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(.primary.opacity(0.08)))
        .accessibilityLabel("Inspect attachment, " + attachment.title)
        .popover(isPresented:$inspecting) {
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    Text(attachment.title).font(.headline)
                    if let fileName = attachment.fileName {
                        detail("File",fileName)
                        if let fileText = attachment.fileText { detail("Contents",fileText) }
                    } else if let selection = attachment.selectionText {
                        detail("Selection",selection)
                    }
                    if let image = attachment.image {
                        Image(decorative:image,scale:1).resizable().aspectRatio(contentMode:.fit).frame(maxHeight:150)
                        if attachment.imageNeedsConsent {
                            Text(attachment.includeDetails ? "The larger screenshot will be shared." : "This screenshot extends beyond your selection. It stays local unless you include extra context.").font(.caption)
                        }
                        detail("Image","\(image.width) × \(image.height) pixels")
                        Button("Copy image") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([NSImage(cgImage:image,size:.zero)])
                        }
                    } else if attachment.fileName == nil {
                        if attachment.imageNeedsConsent {
                            Text(attachment.includeDetails ? "The larger screenshot will be shared." : "This screenshot extends beyond your selection. It stays local unless you include extra context.").font(.caption)
                        }
                        detail("Image",attachment.imageStatus)
                        if attachment.imageStatus == "Screenshot access required" {
                            Button("Enable screenshot access",action:enableImage).controlSize(.small)
                        }
                    }
                    if attachment.fileName == nil && attachment.hasExtraDetails {
                        Divider()
                        Text("Extra context").font(.headline)
                        Text("Only shared when included below.").font(.caption).foregroundStyle(.secondary)
                        detail("App",attachment.app)
                        if !attachment.windowTitle.isEmpty { detail("Window",attachment.windowTitle) }
                        detail("Element",attachment.role)
                        ForEach(attachment.fields.indices.filter {
                            attachment.fields[$0].0 != "Selected text" && attachment.fields[$0].0 != "Clicked text"
                        },id:\.self) { i in
                            detail(attachment.fields[i].0,attachment.fields[i].1)
                        }
                        if let includeDetails {
                            Toggle("Include this extra context",isOn:Binding(
                                get:{ attachment.includeDetails },set:includeDetails
                            ))
                        } else if attachment.includeDetails {
                            Text("Extra context included").font(.caption)
                        }
                    }
                    if attachment.fileName == nil && !AXIsProcessTrusted() {
                        Button("Enable element access") {
                            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary)
                        }
                    }
                }.textSelection(.enabled).padding(16).frame(maxWidth:.infinity,alignment:.leading)
            }.frame(width:390,height:350)
        }
    }

    private func detail(_ name:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout).fixedSize(horizontal:false,vertical:true)
        }
    }
}

struct SelectionChat: View {
    @ObservedObject var picker: ContextPicker
    @FocusState private var editing: Bool
    @FocusState private var searching: Bool
    @State private var hoveredRow: String?
    var body: some View {
        GeometryReader { geo in
            Group {
                if picker.page == .compose {
                    compactComposer
                } else {
                    HStack(spacing:0) {
                        sidebar.frame(width:min(284,max(192,geo.size.width * 0.26)))
                        Divider()
                        VStack(alignment:.leading,spacing:0) {
                            HStack(spacing:12) {
                                if picker.choosing || picker.destination != nil {
                                    Button(action:picker.cancelOrClose) {
                                        Label("Back",systemImage:"chevron.left").font(.system(size:14,weight:.medium))
                                            .frame(minWidth:76,minHeight:44).contentShape(Rectangle())
                                    }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(picker.routing)
                                }
                                Spacer()
                                Button { picker.close() } label: {
                                    Image(systemName:"xmark").font(.system(size:13,weight:.semibold))
                                        .frame(width:44,height:44).contentShape(Rectangle())
                                }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close capture")
                            }.padding(.horizontal,16).padding(.top,5)
                            Text(picker.page == .agents ? "Choose an agent" : picker.provider + " conversations")
                                .font(.system(size:25,weight:.semibold)).padding(.horizontal,26).padding(.bottom,8)
                            if picker.page == .agents { agentList }
                            else { conversationList }

                        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                            .background(Color.white.opacity(0.86))
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius:22,style:.continuous)).glass(22)
        }
        .onAppear { editing = picker.page == .compose; searching = picker.page == .conversations }
        .onChange(of:picker.page) { _,page in
            editing = page == .compose
            searching = page == .conversations
        }
    }

    private var fileButton: some View {
        Button(action:picker.chooseFile) {
            Image(systemName:"paperclip").frame(width:36,height:36).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(picker.choosingFile || picker.routing).help("Attach file (⌘O)").accessibilityLabel("Attach file")
    }

    private var compactComposer: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                Button(action:picker.destination == nil ? picker.chooseDestination : picker.cancelOrClose) {
                    Image(systemName:"chevron.left").frame(width:40,height:44).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Choose destination (⌘K)").disabled(picker.routing)
                if let dest = picker.destination { providerIcon(dest.provider,size:29) }
                Button(action:picker.chooseDestination) {
                    VStack(alignment:.leading,spacing:2) {
                        if let dest = picker.destination {
                            Text(dest.provider).font(.system(size:12)).foregroundStyle(.secondary)
                        }
                        Text(picker.destination?.title ?? (picker.localOnly ? "Keep in Swallow" : "Choose conversation"))
                            .font(.system(size:17,weight:.semibold)).lineLimit(1)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(picker.routing)
                if picker.destination != nil || picker.localOnly {
                    Button(action:picker.clearDestination) { Image(systemName:"xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.plain).disabled(picker.routing).help("Clear destination (⌘⌫)").accessibilityLabel("Clear destination")
                }
                Spacer()
                Button { picker.close() } label: { Image(systemName:"xmark").frame(width:36,height:36).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close capture")
            }.padding(.horizontal,10).padding(.top,7)
            ScrollView(.horizontal) {
                HStack(spacing:8) {
                    ForEach(picker.captures.indices,id:\.self) { i in
                        AttachmentRow(attachment:picker.captures[i],enableImage:picker.enableImage,
                                      includeDetails:{ picker.includeDetails($0,at:i) }).frame(maxWidth:275)
                    }
                    fileButton
                    Button(action:picker.addContext) {
                        Image(systemName:"plus").foregroundStyle(.secondary)
                            .frame(width:36,height:36).background(.white.opacity(0.4),in:Circle()).contentShape(Circle())
                    }.buttonStyle(.plain).disabled(!picker.canAdd).help("Add context").accessibilityLabel("Add context")
                }
            }.frame(height:58).padding(.horizontal,18)
            composer
        }
        .fixedSize(horizontal:false,vertical:picker.messages.isEmpty || picker.destination != nil)
        .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { picker.fitComposer($0) }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
         .background(Color.white.opacity(0.78))
    }

    private var composer: some View {
        VStack(alignment:.leading,spacing:0) {
            if !picker.messages.isEmpty && picker.destination == nil {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment:.trailing,spacing:12) {
                            ForEach(picker.messages) { message in
                                VStack(alignment:.leading,spacing:8) {
                                    Text(message.text).font(.system(size:16)).textSelection(.enabled)
                                        .fixedSize(horizontal:false,vertical:true)
                                    ForEach(message.attachments.indices,id:\.self) { i in
                                        AttachmentRow(attachment:message.attachments[i],enableImage:picker.enableImage)
                                    }
                                }.padding(9).background(Color(red:0.89,green:0.93,blue:0.98),in:RoundedRectangle(cornerRadius:15))
                                .frame(maxWidth:430,alignment:.trailing).id(message.id)
                            }
                        }.frame(maxWidth:.infinity,alignment:.trailing).padding(.horizontal,14).padding(.vertical,12)
                    }.onChange(of:picker.messages.count) { _,_ in
                        if let id = picker.messages.last?.id { reader.scrollTo(id,anchor:.bottom) }
                    }
                }
            }

            HStack(alignment:.bottom,spacing:12) {
                TextField(picker.destination == nil ? "Ask about this selection…" : "Type or dictate your message…",text:$picker.draft,axis:.vertical)
                    .font(.system(size:14)).lineLimit(1...4).textFieldStyle(.plain)
                    .disabled(picker.routing).focused($editing).accessibilityLabel("Question about selection")
                    .onKeyPress(keys:[.return],phases:.down) { press in
                        guard press.modifiers.isEmpty else { return .ignored }
                        picker.submit()
                        return .handled
                    }.padding(.vertical,2)
                Button { picker.submit(); editing = true } label: {
                    if picker.routing { ProgressView().controlSize(.small) }
                    else if let dest = picker.destination {
                        Text(dest.action).font(.system(size:14,weight:.semibold))
                            .padding(.horizontal,9).padding(.vertical,6)
                            .foregroundStyle(.white).background(Color.accentColor,in:Capsule())
                    } else {
                        Image(systemName:"arrow.up").font(.system(size:13,weight:.bold))
                            .foregroundStyle(.white).frame(width:34,height:34).background(Color.accentColor,in:Circle())
                    }
                }.buttonStyle(.plain).disabled(!picker.canSubmit).opacity(picker.canSubmit ? 1 : 0.55)
                    .accessibilityLabel(picker.destination?.action ?? (picker.localOnly ? "Add local message" : "Choose conversation"))
            }.padding(.horizontal,10).padding(.vertical,7)
                .background(.white.opacity(0.78),in:RoundedRectangle(cornerRadius:15))
                .overlay(RoundedRectangle(cornerRadius:15).strokeBorder(.primary.opacity(0.09)))
                .padding(.horizontal,18).padding(.top,12).padding(.bottom,12)
            if !picker.feedback.isEmpty {
                HStack { Text(picker.feedback).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).accessibilityLabel(picker.feedback)
                    if let dest = picker.destination, dest.queues, let url = dest.chat.agent.url {
                        Button("Open chat") {
                            guard let app = TrustedProviders.app(dest.chat.agent.bundle) else { return }
                            NSWorkspace.shared.open([url],withApplicationAt:app,configuration:NSWorkspace.OpenConfiguration(),completionHandler:nil)
                        }.buttonStyle(.link).font(.caption)
                    }
                }.padding(.horizontal,16)
            }
            if let dest = picker.destination, let note = dest.clipboardNotice {
                Text(note).font(.caption).foregroundStyle(.secondary).padding(.horizontal,16)
            }
        }.padding(.bottom,14)
    }

    private var sidebar: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:9) {
                if let mark = NSImage(named:"SwallowMark") { Image(nsImage:mark).resizable().frame(width:24,height:24) }
                Text("Swallow").font(.system(size:19,weight:.semibold))
            }.padding(.bottom,8)
            if picker.page == .conversations {
                ForEach(Array(picker.providers.enumerated()),id:\.element) { index,name in
                    Button { picker.selectProvider(name); searching = true } label: {
                        HStack(spacing:8) {
                            providerIcon(name,size:22)
                            Text(name).font(.system(size:15,weight:picker.provider == name ? .semibold : .regular))
                            Spacer()
                            Text("⌘" + String(index+1)).font(.caption).foregroundStyle(.secondary)
                        }.padding(.horizontal,10).frame(height:38).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .background(picker.provider == name ? Color.white.opacity(0.75) : .clear,in:RoundedRectangle(cornerRadius:9))
                        .accessibilityAddTraits(picker.provider == name ? .isSelected : [])
                }
                Divider()
            }
            HStack {
                Text("Context").font(.system(size:14,weight:.semibold)).foregroundStyle(.secondary)
                Spacer()
                fileButton
                Button(action:picker.addContext) {
                    Image(systemName:"plus").font(.system(size:16,weight:.medium))
                        .frame(width:36,height:36).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!picker.canAdd).accessibilityLabel("Add context").help("Select more context")
            }
            ScrollView {
                VStack(spacing:7) {
                    ForEach(picker.captures.indices,id:\.self) { i in
                        AttachmentRow(attachment:picker.captures[i],enableImage:picker.enableImage,
                                      includeDetails:{ picker.includeDetails($0,at:i) })
                    }
                }
            }
            if picker.page == .conversations, let name = picker.providers.first(where:{ $0 == picker.provider }),
               let notice = picker.destinations.first(where:{ $0.provider == name })?.clipboardNotice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
            if picker.choosing { routeFooter }
        }.padding(17).frame(maxHeight:.infinity,alignment:.topLeading)
            .background(Color.white.opacity(0.55))
    }

    @ViewBuilder private func providerIcon(_ name:String,size:CGFloat) -> some View {
        if let bundle = picker.destinations.first(where:{ $0.provider == name })?.chat.agent.bundle,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundle) {
            Image(nsImage:NSWorkspace.shared.icon(forFile:url.path)).resizable().frame(width:size,height:size)
        } else {
            Image(systemName:"bubble.left.and.bubble.right").frame(width:size,height:size)
        }
    }

    private var agentList: some View {
        VStack(spacing:6) {
            if picker.providers.isEmpty {
                Text(picker.loadingRoutes ? "Loading agents…" : "No conversations found")
                    .foregroundStyle(.secondary).padding()
            }
            ForEach(Array(picker.providers.enumerated()),id:\.element) { index,name in
                Button { picker.selectProvider(name) } label: {
                    HStack(spacing:12) {
                        providerIcon(name,size:28)
                        Text(name).font(.system(size:16,weight:.semibold))
                        Spacer()
                        Text("⌘" + String(index+1)).font(.callout).foregroundStyle(.secondary)
                        Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.padding(.horizontal,14).frame(minHeight:48).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .background(index == picker.highlighted ? Color.accentColor.opacity(0.14) : Color.white.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
            }
            Spacer(minLength:4)
        }.padding(18)
    }

    private var conversationList: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField(picker.provider.isEmpty ? "Search conversations" : "Search " + picker.provider + " conversations",text:$picker.query)
                    .font(.system(size:17)).textFieldStyle(.plain).focused($searching)
                    .onAppear {
                        DispatchQueue.main.async { if picker.page == .conversations { searching = true } }
                    }
            }.padding(10).background(.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:9))
            let rows = picker.matches
            if rows.isEmpty {
                Text(picker.loadingRoutes ? "Loading conversations…" : "No matching conversations")
                    .font(.callout).foregroundStyle(.secondary).padding(8)
                Spacer()
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing:2) {
                            ForEach(Array(rows.enumerated()),id:\.element.id) { index,dest in
                                HStack(spacing:4) {
                                Button { picker.finishChoosing(dest) } label: {
                                    HStack {
                                        VStack(alignment:.leading,spacing:2) {
                                            Text(dest.title).font(.system(size:15,weight:.medium)).lineLimit(2)
                                            if !dest.folder.isEmpty { Text(dest.folder).font(.system(size:13)).foregroundStyle(.secondary).lineLimit(1) }
                                        }
                                        Spacer()
                                        if dest.chat.activity > 0 {
                                            let date = Date(timeIntervalSince1970:dest.chat.activity)
                                            Text(date,format:.relative(presentation:.named)).font(.system(size:13))
                                                .foregroundStyle(.secondary).fixedSize()
                                                .help("Last activity · " + date.formatted())
                                                .accessibilityLabel("Last activity " + date.formatted())
                                        }
                                        if picker.destination?.id == dest.id { Image(systemName:"checkmark") }
                                    }.frame(minHeight:33).padding(.vertical,5).padding(.horizontal,10).contentShape(Rectangle())
                                }.buttonStyle(.plain).help(dest.title + " · " + dest.id)
                                Button { picker.send(to:dest) } label: {
                                    Image(systemName:dest.queues || dest.chat.claudeRecord != nil ? "paperplane" : "arrow.up.forward.app")
                                        .font(.system(size:15)).frame(width:40,height:40).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(!picker.canAdd)
                                    .help([dest.action + " · " + dest.title + " (⌘↩)",dest.clipboardNotice].compactMap { $0 }.joined(separator:"\n"))
                                    .accessibilityLabel(dest.action + " · " + dest.title)
                                    .accessibilityHint(dest.clipboardNotice ?? "")
                                }.id(dest.id).onHover { inside in
                                    if inside { hoveredRow = dest.id } else if hoveredRow == dest.id { hoveredRow = nil }
                                }
                                    .background(index == picker.highlighted ? Color.accentColor.opacity(0.12) : hoveredRow == dest.id ? Color.primary.opacity(0.045) : .clear,in:RoundedRectangle(cornerRadius:7))
                            }
                        }
                    }.onChange(of:picker.highlighted) { _,i in
                        if let i, rows.indices.contains(i) { reader.scrollTo(rows[i].id) }
                    }.onChange(of:picker.provider) { _,_ in if let first = rows.first { reader.scrollTo(first.id,anchor:.top) } }
                    .onChange(of:picker.query) { _,_ in if let first = rows.first { reader.scrollTo(first.id) } }
                }
            }
        }.padding(.horizontal,24).padding(.bottom,16)
    }

    private var routeFooter: some View {
        VStack(alignment:.leading,spacing:10) {
            Divider()
            VStack(alignment:.leading,spacing:9) {
                Button("Keep in Swallow    ⌘L") { picker.finishChoosing(nil) }
                if picker.destination != nil || picker.localOnly {
                    Button("Clear destination    ⌘⌫",action:picker.clearDestination)
                }
            }.buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size:14))
        }
    }
}
